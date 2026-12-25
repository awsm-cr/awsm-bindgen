# :nodoc:
# Allocates memory for what the component receives.
fun __awsm_realloc = "cabi_realloc"(old : Void*, old_size : LibC::SizeT, align : LibC::SizeT, size : LibC::SizeT) : Void*
  # Nothing is allocated for no bytes, but the address has to be aligned.
  return Pointer(Void).new(align.to_u64) if size == 0
  Awsm::Bindings::Runtime.uninterrupted do
    if old_size > 0
      GC.realloc(old, size)
    elsif align < 4
      # There is no place for addresses in this.
      GC.malloc_atomic(size)
    else
      GC.malloc(size)
    end
  end
end

# :nodoc:
# Allocates memory for the implementation of WASI, which nothing refers to.
fun __awsm_realloc_adapter = "cabi_realloc_adapter"(old : Void*, old_size : LibC::SizeT, align : LibC::SizeT, size : LibC::SizeT) : Void*
  return Pointer(Void).new(align.to_u64) if size == 0
  memory = LibC.realloc(old_size == 0 ? Pointer(Void).null : old, size)
  LibIntrinsics.debugtrap if memory.null?
  memory
end
