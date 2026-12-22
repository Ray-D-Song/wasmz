(component
  (core module $provider
    (global $calls (export "calls") (mut i32) (i32.const 0))
    (func $init i32.const 1 global.set $calls)
    (start $init)
    (func (export "pair") (param i32 i32) (result i32 i32)
      local.get 0 local.get 1)
    (func (export "fail") unreachable))
  (core instance $p (instantiate $provider))
  (core module $consumer
    (import "p" "calls" (global $calls (mut i32)))
    (import "p" "pair" (func $pair (param i32 i32) (result i32 i32)))
    (import "p" "fail" (func $fail))
    (memory (export "mem") 1 3)
    (func (export "alloc") (param i32 i32 i32 i32) (result i32)
      i32.const 1 memory.grow i32.const 16 i32.shl)
    (func (export "copy") (param i32 i32) (result i32) (local $n i32)
      i32.const 8 local.get 0 local.get 1 call $pair local.set $n i32.store
      i32.const 12 local.get $n i32.store i32.const 8)
    (func (export "release") (param i32)
      local.get 0 i32.load i32.const 0 local.get 0 i32.load offset=4 memory.fill
      global.get $calls i32.const 1 i32.add global.set $calls)
    (func (export "count") (result i32) global.get $calls)
    (func (export "fail") call $fail))
  (core instance $c (instantiate $consumer (with "p" (instance $p))))
  (func (export "copy") (param "text" string) (result string)
    (canon lift (core func $c "copy") (memory (core memory $c "mem")) (realloc (core func $c "alloc")) (post-return (core func $c "release"))))
  (func (export "count") (result u32) (canon lift (core func $c "count")))
  (func (export "fail") (canon lift (core func $c "fail"))))
