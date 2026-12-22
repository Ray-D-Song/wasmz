use wasmz::{Component, Engine};

#[test]
fn pure_component_needs_no_wasi_library() {
    let engine = Engine::new().unwrap();
    let component = Component::compile(
        &engine,
        include_bytes!("../../../tests/wasi/preview2/composed.wasm"),
    )
    .unwrap();
    let mut instance = component.instantiate_pure().unwrap();
    drop(component);
    drop(engine);
    assert_eq!(instance.call_number("count").unwrap(), 1);
    assert!(instance.call_number("fail").is_err());
}
