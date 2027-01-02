lib LibC
  fun __wasm_call_ctors
end

# :nodoc:
# Runs the top level of the program. The host calls this before anything else.
fun __awsm_initialize = "_initialize" : Nil
  LibC.__wasm_call_ctors
  GC.init
  Crystal.init_runtime
  Awsm::Bindings::Runtime.enter { __awsm_initialize_body }
end

# :nodoc:
# Executes top-level user code for the component and enables unbuffered `STDOUT`.
@[NoInline]
def __awsm_initialize_body : Nil
  name = "component".to_unsafe
  Crystal.main_user_code(1, pointerof(name))
  STDOUT.sync = true
end
