lib LibC
  fun __wasm_call_ctors
end

# :nodoc:
# Runs the top level of the program. The host calls this before anything else.
fun __awsm_initialize = "_initialize" : Nil
  LibC.__wasm_call_ctors
  Crystal.init_runtime
  Awsm::Bindings::Runtime.enter { __awsm_initialize_body }
end

# :nodoc:
@[NoInline]
def __awsm_initialize_body : Nil
  name = "component".to_unsafe
  Crystal.main_user_code(1, pointerof(name))
  STDOUT.sync = true
end

# :nodoc:
# Allocates memory for what the component receives.
fun __awsm_realloc = "cabi_realloc"(old : Void*, old_size : LibC::SizeT, align : LibC::SizeT, size : LibC::SizeT) : Void*
  # Nothing is allocated for no bytes, but the address has to be aligned.
  return Pointer(Void).new(align.to_u64) if size == 0
  # What malloc returns is aligned to 16 bytes, more than anything needs.
  memory = LibC.realloc(old_size == 0 ? Pointer(Void).null : old, size)
  LibIntrinsics.debugtrap if memory.null?
  memory
end
