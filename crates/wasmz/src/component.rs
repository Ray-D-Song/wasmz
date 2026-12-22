use super::{Engine, Error, Result, sys};
use std::{ffi::c_void, ptr};

#[cfg(feature = "wasi")]
mod wasi;
#[cfg(feature = "wasi")]
pub use wasi::{HttpRequest, HttpResponse, Wasi2Host};

pub struct Component(*mut sys::wasmz_component_t);
pub struct ComponentInstance<'h> {
    ptr: *mut sys::wasmz_component_instance_t,
    _host: std::marker::PhantomData<&'h mut ()>,
}
fn check(err: *mut sys::wasmz_error_t) -> Result<()> {
    if err.is_null() {
        Ok(())
    } else {
        Err(Error::from_ptr(err))
    }
}
impl Component {
    pub fn compile(engine: &Engine, bytes: &[u8]) -> Result<Self> {
        let mut p = ptr::null_mut();
        check(unsafe {
            sys::wasmz_component_new(engine.ptr, bytes.as_ptr(), bytes.len(), &mut p)
        })?;
        Ok(Self(p))
    }
    /// Instantiate a component without supplying host imports.
    pub fn instantiate_pure(&self) -> Result<ComponentInstance<'static>> {
        let mut p = ptr::null_mut();
        check(unsafe { sys::wasmz_component_instantiate_with(self.0, ptr::null(), &mut p) })?;
        Ok(ComponentInstance {
            ptr: p,
            _host: std::marker::PhantomData,
        })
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

fn view(s: &str) -> sys::wasmz_bytes_t {
    sys::wasmz_bytes_t {
        ptr: s.as_ptr(),
        len: s.len(),
    }
}
impl ComponentInstance<'_> {
    /// Call a top-level function with no arguments and one numeric result.
    pub fn call_number(&mut self, name: &str) -> Result<u64> {
        unsafe extern "C" fn receive(ctx: *mut c_void, v: *const sys::wasmz_value_t) -> i32 {
            unsafe {
                if (*v).kind != 1 {
                    return -1;
                }
                *ctx.cast::<u64>() = (*v).number;
            }
            0
        }
        let mut result = 0u64;
        check(unsafe {
            sys::wasmz_component_call(
                self.ptr,
                view(""),
                view(name),
                ptr::null(),
                0,
                Some(receive),
                (&raw mut result).cast(),
            )
        })?;
        Ok(result)
    }
}
