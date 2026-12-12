(module
  (import "wasi_snapshot_preview1" "fd_write"
    (func $write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  ;; Three one-byte iovecs. Leave offset 24 for nwritten.
  (data (i32.const 0)
    "\20\00\00\00\01\00\00\00"
    "\21\00\00\00\01\00\00\00"
    "\22\00\00\00\01\00\00\00")
  (data (i32.const 32) "ABC")
  (func (export "_start")
    (if (call $write (i32.const 1) (i32.const 0) (i32.const 3) (i32.const 24))
      (then unreachable))
    (if (i32.ne (i32.load (i32.const 24)) (i32.const 3)) (then unreachable))
    (if (call $write (i32.const 2) (i32.const 0) (i32.const 2) (i32.const 24))
      (then unreachable))
    (if (i32.ne (i32.load (i32.const 24)) (i32.const 2)) (then unreachable))))
