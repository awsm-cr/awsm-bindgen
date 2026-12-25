;; Reads the arguments of its functions only after `open` was called, and returns the
;; sum of their bytes. Until then, it takes no calls.
(component
  (core module $memory
    (memory (export "memory") 1)
    (global $next (mut i32) (i32.const 1024))
    (func (export "realloc") (param i32 i32 i32 i32) (result i32)
      (global.get $next)
      (global.set $next (i32.add (global.get $next) (local.get 3)))))
  (core instance $memory (instantiate $memory))
  (core func $inc (canon backpressure.inc))
  (core func $dec (canon backpressure.dec))
  (core func $return (canon task.return (result u32)))
  (core module $code
    (import "" "memory" (memory 1))
    (import "" "inc" (func $inc))
    (import "" "dec" (func $dec))
    (import "" "return" (func $return (param i32)))
    (func $start (call $inc))
    (start $start)
    (func (export "open") (call $dec))
    (func (export "callback") (param i32 i32 i32) (result i32) (unreachable))
    (func (export "sum") (param $at i32) (param $size i32) (result i32)
      (local $sum i32)
      (block $done
        (loop $next
          (br_if $done (i32.eqz (local.get $size)))
          (local.set $size (i32.sub (local.get $size) (i32.const 1)))
          (local.set $sum (i32.add (local.get $sum) (i32.load8_u (i32.add (local.get $at) (local.get $size)))))
          (br $next)))
      (call $return (local.get $sum))
      (i32.const 0)))
  (core instance $code (instantiate $code (with "" (instance
    (export "memory" (memory $memory "memory"))
    (export "inc" (func $inc))
    (export "dec" (func $dec))
    (export "return" (func $return))))))
  (func $text async (param "value" string) (result u32)
    (canon lift (core func $code "sum") async (callback (core func $code "callback")) (memory (core memory $memory "memory")) (realloc (core func $memory "realloc"))))
  (func $bytes async (param "value" (list u8)) (result u32)
    (canon lift (core func $code "sum") async (callback (core func $code "callback")) (memory (core memory $memory "memory")) (realloc (core func $memory "realloc"))))
  (func $open (canon lift (core func $code "open")))
  (instance $late (export "text" (func $text)) (export "bytes" (func $bytes)) (export "open" (func $open)))
  (export "test:driver/late" (instance $late)))
