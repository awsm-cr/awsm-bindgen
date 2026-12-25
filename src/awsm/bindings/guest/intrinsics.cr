module Awsm::Bindings
  # :nodoc:
  # Builtins of the component model that are the same for all types.
  @[Link(wasm_import_module: "$root")]
  lib Intrinsics
    fun waitable_set_new = "$root![waitable-set-new]" : Int32
    fun waitable_set_wait = "$root![waitable-set-wait]"(set : Int32, event : Int32*) : Int32
    fun waitable_set_drop = "$root![waitable-set-drop]"(set : Int32)
    fun waitable_join = "$root![waitable-join]"(waitable : Int32, set : Int32)
    fun subtask_drop = "$root![subtask-drop]"(subtask : Int32)
    fun context_get = "$root![context-get-0]" : Int32
    fun context_set = "$root![context-set-0]"(value : Int32)
    fun error_context_new = "$root![error-context-new-utf8]"(message : Int32, size : Int32) : Int32
    fun error_context_debug_message = "$root![error-context-debug-message-utf8]"(context : Int32, result : Int32)
    fun error_context_drop = "$root![error-context-drop]"(context : Int32)
  end
end
