#![cfg(feature = "wasi")]
use wasmz::{Component, Engine, Wasi2Host};
#[test]
fn command_exit_and_dependencies() {
    let engine = Engine::new().unwrap();
    let mut host = Wasi2Host::new().unwrap();
    assert!(Component::compile(&engine, b"bad").is_err());
    let component = Component::compile(
        &engine,
        include_bytes!("../../../tests/wasi/preview2/exit-code.wasm"),
    )
    .unwrap();
    let mut instance = component.instantiate(&mut host).unwrap();
    drop(component);
    drop(engine);
    assert_eq!(instance.run_command().unwrap(), 7);
}

#[test]
fn streaming_proxy() {
    let engine = Engine::new().unwrap();
    let mut host = Wasi2Host::new().unwrap();
    let component = Component::compile(
        &engine,
        include_bytes!("../../../tests/wasi/preview2/proxy.wasm"),
    )
    .unwrap();
    let mut instance = component.instantiate(&mut host).unwrap();
    for path in ["/first", "/second"] {
        let mut out = Vec::new();
        let response = instance
            .handle_http(
                wasmz::HttpRequest {
                    method: "POST",
                    path,
                    authority: Some("localhost"),
                    https: false,
                    headers: &[],
                    body: &mut &b"abc"[..],
                },
                &mut out,
            )
            .unwrap();
        assert_eq!(response.status, 201);
        assert_eq!(response.headers[0].1, path.as_bytes());
        assert_eq!(out, b"echo:abc");
    }
}

#[test]
fn native_and_adapted_stdout() {
    use std::{cell::RefCell, io, rc::Rc};
    #[derive(Clone, Default)]
    struct Output(Rc<RefCell<Vec<u8>>>);
    impl io::Write for Output {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            self.0.borrow_mut().extend_from_slice(bytes);
            Ok(bytes.len())
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }
    let engine = Engine::new().unwrap();
    for bytes in [
        &include_bytes!("../../../tests/wasi/preview2/command.wasm")[..],
        &include_bytes!("../../../tests/wasi/preview2/adapted.wasm")[..],
    ] {
        let component = Component::compile(&engine, bytes).unwrap();
        let mut host = Wasi2Host::new().unwrap();
        let output = Output::default();
        host.set_stdio(io::empty(), output.clone(), io::sink());
        host.set_args(&["cmd", "abc"]).unwrap();
        let mut instance = component.instantiate(&mut host).unwrap();
        assert_eq!(instance.run_command().unwrap(), 0);
        assert_eq!(&*output.0.borrow(), b"hello: abc\n");
    }
}
