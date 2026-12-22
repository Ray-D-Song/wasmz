use super::{sys, Engine, Error, ErrorKind, Result};
use std::{
    ffi::{c_void, CString},
    io::{Read, Write},
    ptr, slice,
};

pub struct Component(*mut sys::wasmz_component_t);
pub struct Wasi2Host {
    ptr: *mut sys::wasmz_wasi2_host_t,
    streams: Box<Streams>,
    callbacks: Box<sys::wasmz_wasi2_stdio_t>,
}
struct Streams {
    input: Box<dyn Read>,
    out: Box<dyn Write>,
    err: Box<dyn Write>,
}
pub struct ComponentInstance<'h> {
    ptr: *mut sys::wasmz_component_instance_t,
    _host: std::marker::PhantomData<&'h mut Wasi2Host>,
}
fn check(err: *mut sys::wasmz_error_t) -> Result<()> {
    if err.is_null() {
        Ok(())
    } else {
        Err(Error::from_ptr(err))
    }
}
fn string(s: &str) -> Result<CString> {
    CString::new(s).map_err(|e| Error {
        kind: ErrorKind::Unknown,
        message: e.to_string(),
    })
}
impl Component {
    pub fn compile(engine: &Engine, bytes: &[u8]) -> Result<Self> {
        let mut p = ptr::null_mut();
        check(unsafe {
            sys::wasmz_component_new(engine.ptr, bytes.as_ptr(), bytes.len(), &mut p)
        })?;
        Ok(Self(p))
    }
    pub fn instantiate<'h>(&self, h: &'h mut Wasi2Host) -> Result<ComponentInstance<'h>> {
        let mut p = ptr::null_mut();
        check(unsafe { sys::wasmz_component_instantiate(self.0, h.ptr, &mut p) })?;
        Ok(ComponentInstance {
            ptr: p,
            _host: std::marker::PhantomData,
        })
    }
}
unsafe extern "C" fn read(ctx: *mut c_void, b: *mut u8, n: usize) -> isize {
    std::panic::catch_unwind(|| unsafe {
        (*ctx.cast::<Streams>())
            .input
            .read(slice::from_raw_parts_mut(b, n))
            .map_or(-1, |n| n as isize)
    })
    .unwrap_or(-1)
}
unsafe extern "C" fn write<const STDERR: bool>(ctx: *mut c_void, b: *const u8, n: usize) -> i32 {
    std::panic::catch_unwind(|| unsafe {
        let streams = &mut *ctx.cast::<Streams>();
        let dst = if STDERR {
            &mut streams.err
        } else {
            &mut streams.out
        };
        dst.write_all(slice::from_raw_parts(b, n))
            .and_then(|_| dst.flush())
            .map_or(-1, |_| 0)
    })
    .unwrap_or(-1)
}
impl Wasi2Host {
    pub fn new() -> Result<Self> {
        let ptr = unsafe { sys::wasmz_wasi2_host_new() };
        if ptr.is_null() {
            return Err(Error {
                kind: ErrorKind::Unknown,
                message: "host allocation failed".into(),
            });
        }
        let mut streams = Box::new(Streams {
            input: Box::new(std::io::empty()),
            out: Box::new(std::io::sink()),
            err: Box::new(std::io::sink()),
        });
        let callbacks = Box::new(sys::wasmz_wasi2_stdio_t {
            ctx: (&mut *streams as *mut Streams).cast(),
            read: Some(read),
            stdout_write: Some(write::<false>),
            stderr_write: Some(write::<true>),
        });
        let mut h = Self {
            ptr,
            streams,
            callbacks,
        };
        check(unsafe { sys::wasmz_wasi2_set_stdio(ptr, &mut *h.callbacks) })?;
        Ok(h)
    }
    pub fn set_stdio(
        &mut self,
        input: impl Read + 'static,
        out: impl Write + 'static,
        err: impl Write + 'static,
    ) {
        *self.streams = Streams {
            input: Box::new(input),
            out: Box::new(out),
            err: Box::new(err),
        };
    }
    pub fn set_args(&mut self, args: &[&str]) -> Result<()> {
        let values = args.iter().map(|s| string(s)).collect::<Result<Vec<_>>>()?;
        let ptrs = values.iter().map(|s| s.as_ptr()).collect::<Vec<_>>();
        check(unsafe { sys::wasmz_wasi2_set_args(self.ptr, ptrs.as_ptr(), args.len()) })
    }
    pub fn set_env(&mut self, env: &[(&str, &str)]) -> Result<()> {
        let values = env
            .iter()
            .map(|(k, v)| Ok((string(k)?, string(v)?)))
            .collect::<Result<Vec<_>>>()?;
        let keys = values.iter().map(|(k, _)| k.as_ptr()).collect::<Vec<_>>();
        let vals = values.iter().map(|(_, v)| v.as_ptr()).collect::<Vec<_>>();
        check(unsafe {
            sys::wasmz_wasi2_set_env(self.ptr, keys.as_ptr(), vals.as_ptr(), env.len())
        })
    }
    pub fn set_cwd(&mut self, path: &str) -> Result<()> {
        check(unsafe { sys::wasmz_wasi2_set_cwd(self.ptr, string(path)?.as_ptr()) })
    }
    pub fn preopen(&mut self, path: &str, guest: &str, writable: bool) -> Result<()> {
        check(unsafe {
            sys::wasmz_wasi2_preopen(
                self.ptr,
                string(path)?.as_ptr(),
                string(guest)?.as_ptr(),
                writable.into(),
            )
        })
    }
    pub fn set_permissions(
        &mut self,
        dns: bool,
        listen: bool,
        connect: bool,
        http: bool,
    ) -> Result<()> {
        check(unsafe {
            sys::wasmz_wasi2_set_permissions(
                self.ptr,
                dns.into(),
                listen.into(),
                connect.into(),
                http.into(),
            )
        })
    }
}
impl ComponentInstance<'_> {
    pub fn run_command(&mut self) -> Result<u8> {
        let mut status = 0;
        check(unsafe { sys::wasmz_component_run_command(self.ptr, &mut status) })?;
        Ok(status)
    }
}
impl Drop for Component {
    fn drop(&mut self) {
        unsafe { sys::wasmz_component_delete(self.0) }
    }
}
impl Drop for ComponentInstance<'_> {
    fn drop(&mut self) {
        unsafe { sys::wasmz_component_instance_delete(self.ptr) }
    }
}
impl Drop for Wasi2Host {
    fn drop(&mut self) {
        unsafe { sys::wasmz_wasi2_host_delete(self.ptr) }
    }
}

impl Wasi2Host {
    pub fn set_ca_file(&mut self, path: &str) -> Result<()> {
        check(unsafe { sys::wasmz_wasi2_set_ca_file(self.ptr, string(path)?.as_ptr()) })
    }
}

pub struct HttpRequest<'a> {
    pub method: &'a str,
    pub path: &'a str,
    pub authority: Option<&'a str>,
    pub https: bool,
    pub headers: &'a [(&'a str, &'a [u8])],
    pub body: &'a mut dyn Read,
}
#[derive(Default, Debug)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<(String, Vec<u8>)>,
    pub trailers: Vec<(String, Vec<u8>)>,
}
struct Exchange<'a> {
    input: &'a mut dyn Read,
    output: &'a mut dyn Write,
    response: HttpResponse,
}
type Field = sys::wasmz_wasi2_field_t;
unsafe fn copy_fields(p: *const Field, n: usize) -> Vec<(String, Vec<u8>)> {
    if n == 0 {
        return Vec::new();
    }
    unsafe {
        slice::from_raw_parts(p, n)
            .iter()
            .map(|f| {
                (
                    String::from_utf8_lossy(slice::from_raw_parts(f.name, f.name_len)).into_owned(),
                    slice::from_raw_parts(f.value, f.value_len).to_vec(),
                )
            })
            .collect()
    }
}
unsafe extern "C" fn head(ctx: *mut c_void, status: u16, p: *const Field, n: usize) -> i32 {
    std::panic::catch_unwind(|| unsafe {
        let x = &mut *ctx.cast::<Exchange>();
        x.response.status = status;
        x.response.headers = copy_fields(p, n);
        0
    })
    .unwrap_or(-1)
}
unsafe extern "C" fn finish(ctx: *mut c_void, p: *const Field, n: usize) -> i32 {
    std::panic::catch_unwind(|| unsafe {
        let x = &mut *ctx.cast::<Exchange>();
        x.response.trailers = copy_fields(p, n);
        x.output.flush().map_or(-1, |_| 0)
    })
    .unwrap_or(-1)
}
unsafe extern "C" fn http_read(ctx: *mut c_void, b: *mut u8, n: usize) -> isize {
    std::panic::catch_unwind(|| unsafe {
        let x = &mut *ctx.cast::<Exchange>();
        x.input
            .read(slice::from_raw_parts_mut(b, n))
            .map_or(-1, |n| n as isize)
    })
    .unwrap_or(-1)
}
unsafe extern "C" fn http_write(ctx: *mut c_void, b: *const u8, n: usize) -> i32 {
    std::panic::catch_unwind(|| unsafe {
        let x = &mut *ctx.cast::<Exchange>();
        x.output
            .write_all(slice::from_raw_parts(b, n))
            .and_then(|_| x.output.flush())
            .map_or(-1, |_| 0)
    })
    .unwrap_or(-1)
}
impl ComponentInstance<'_> {
    pub fn handle_http(
        &mut self,
        req: HttpRequest<'_>,
        out: &mut dyn Write,
    ) -> Result<HttpResponse> {
        let method = string(req.method)?;
        let path = string(req.path)?;
        let authority = req.authority.map(string).transpose()?;
        let headers = req
            .headers
            .iter()
            .map(|(k, v)| Field {
                name: k.as_ptr(),
                name_len: k.len(),
                value: v.as_ptr(),
                value_len: v.len(),
            })
            .collect::<Vec<_>>();
        let mut x = Exchange {
            input: req.body,
            output: out,
            response: HttpResponse::default(),
        };
        let mut raw = sys::wasmz_wasi2_http_t {
            ctx: (&mut x as *mut Exchange).cast(),
            method: method.as_ptr(),
            path: path.as_ptr(),
            authority: authority.as_ref().map_or(ptr::null(), |a| a.as_ptr()),
            https: req.https.into(),
            headers: headers.as_ptr(),
            count: headers.len(),
            read: Some(http_read),
            head,
            write: http_write,
            finish,
        };
        check(unsafe { sys::wasmz_component_handle_http(self.ptr, &mut raw) })?;
        Ok(x.response)
    }
}
