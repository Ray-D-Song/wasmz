;; A value below the current frame belongs to the enclosing expression.
(module
  (func (export "table") (param i32) (result i32)
    block $outer
      i32.const 42
      block $inner
        local.get 0
        br_table $inner $outer
      end
      return
    end
    i32.const 7)

  (func (export "branch") (param i32) (result i32)
    block $outer
      i32.const 42
      local.get 0
      if
        br $outer
      end
      return
    end
    i32.const 7)

  (global $value (mut i32) (i32.const 0))
  (func $helper (param i32)
    i32.const 42
    local.get 0
    if
      return
    end
    global.set $value)
  (func (export "void_return") (param i32) (result i32)
    i32.const 7
    global.set $value
    local.get 0
    call $helper
    global.get $value)

  (func (export "branch_else") (param i32) (result i32)
    block $outer
      i32.const 40
      local.get 0
      if (result i32)
        br $outer
      else
        i32.const 2
      end
      i32.add
      return
    end
    i32.const 7))
