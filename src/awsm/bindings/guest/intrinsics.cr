module Awsm::Bindings
  # :nodoc:
  # Builtins of the component model that are the same for all types.
  @[Link(wasm_import_module: "$root")]
  lib Intrinsics
    fun waitable_set_new = "$root![waitable-set-new]" : Int32
    fun waitable_set_wait = "$root![waitable-set-wait]"(set : Int32, event : Int32*) : Int32
    fun waitable_set_poll = "$root![waitable-set-poll]"(set : Int32, event : Int32*) : Int32
    fun waitable_set_drop = "$root![waitable-set-drop]"(set : Int32)
    fun waitable_join = "$root![waitable-join]"(waitable : Int32, set : Int32)
    fun subtask_drop = "$root![subtask-drop]"(subtask : Int32)
    fun subtask_cancel = "$root![subtask-cancel]"(subtask : Int32) : Int32
    fun stream_new_unit = "$root![stream-new-unit]" : Int64
    fun stream_read_unit = "$root![async-lower][stream-read-unit]"(reader : Int32, to : Int32, count : Int32) : Int32
    fun stream_write_unit = "$root![async-lower][stream-write-unit]"(writer : Int32, from : Int32, count : Int32) : Int32
    fun stream_cancel_read_unit = "$root![stream-cancel-read-unit]"(reader : Int32) : Int32
    fun stream_drop_readable_unit = "$root![stream-drop-readable-unit]"(reader : Int32)
    fun stream_drop_writable_unit = "$root![stream-drop-writable-unit]"(writer : Int32)
    fun context_get = "$root![context-get-0]" : Int32
    fun context_set = "$root![context-set-0]"(value : Int32)
    fun error_context_new = "$root![error-context-new-utf8]"(message : Int32, size : Int32) : Int32
    fun error_context_debug_message = "$root![error-context-debug-message-utf8]"(context : Int32, result : Int32)
    fun error_context_drop = "$root![error-context-drop]"(context : Int32)
  end

  # :nodoc:
  # What asynchronous functions need to sleep. `awsm-bindgen build` adds the interface
  # to the world if a program uses it.
  @[Link(wasm_import_module: "wasi:clocks/monotonic-clock@0.3.0")]
  lib Clock
    fun wait_for = "wasi:clocks/monotonic-clock@0.3.0![async-lower]wait-for"(nanoseconds : Int64) : Int32
  end
end
