;; Passes streams of WASI on to the host's `log`. `report` also writes to one.
(component
  (import "wasi:io/error@0.2.0" (instance $errors (export "error" (type (sub resource)))))
  (alias export $errors "error" (type $error))
  (import "wasi:io/streams@0.2.0" (instance $streams
    (alias outer 1 $error (type $error))
    (export "output-stream" (type $stream (sub resource)))
    (type $failure' (variant (case "last-operation-failed" (own $error)) (case "closed")))
    (export "stream-error" (type $failure (eq $failure')))
    (export "[method]output-stream.blocking-write-and-flush"
      (func (param "self" (borrow $stream)) (param "contents" (list u8)) (result (result (error $failure)))))))
  (alias export $streams "output-stream" (type $stream))
  (import "a:b/log" (instance $log
    (alias outer 1 $stream (type $stream'))
    (export "output-stream" (type $stream (eq $stream')))
    (export "attach" (func (param "to" (borrow $stream))))))

  (core module $Memory (memory (export "memory") 1) (data (i32.const 100) "report"))
  (core instance $memory (instantiate $Memory))
  (alias core export $memory "memory" (core memory $bytes))
  (core func $attach (canon lower (func $log "attach")))
  (core func $write (canon lower (func $streams "[method]output-stream.blocking-write-and-flush") (memory $bytes)))
  (core func $drop (canon resource.drop $stream))

  (core module $Main
    (import "" "attach" (func $attach (param i32)))
    (import "" "write" (func $write (param i32 i32 i32 i32)))
    (import "" "drop" (func $drop (param i32)))
    (func (export "report") (param $stream i32)
      (call $attach (local.get $stream))
      (call $write (local.get $stream) (i32.const 100) (i32.const 6) (i32.const 0))
      (call $drop (local.get $stream)))
    (func (export "attach") (param $stream i32)
      (call $attach (local.get $stream))
      (call $drop (local.get $stream))))
  (core instance $main (instantiate $Main
    (with "" (instance (export "attach" (func $attach)) (export "write" (func $write)) (export "drop" (func $drop))))))
  (func (export "report") (param "to" (own $stream)) (canon lift (core func $main "report")))
  (func (export "attach") (param "to" (borrow $stream)) (canon lift (core func $main "attach"))))
