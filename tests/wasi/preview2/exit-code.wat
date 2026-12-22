(component
  (import "wasi:cli/exit@0.2.12" (instance $exit
    (export "exit-with-code" (func (param "status-code" u8)))))
  (core func $exit-code (canon lower (func $exit "exit-with-code")))
  (core module $command
    (import "host" "exit" (func $exit (param i32)))
    (func (export "run") (result i32)
      i32.const 7 call $exit unreachable))
  (core instance $command-instance (instantiate $command
    (with "host" (instance (export "exit" (func $exit-code))))))
  (func $run (result (result)) (canon lift (core func $command-instance "run")))
  (instance (export "wasi:cli/run@0.2.12") (export "run" (func $run))))
