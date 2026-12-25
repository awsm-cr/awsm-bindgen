# Crystal has no garbage collector for WebAssembly. This is where it gets one.
module GC
  # :nodoc:
  def self.init : Nil
    Awsm::Bindings::Runtime::Heap.init
  end

  # :nodoc:
  @[NoInline]
  def self.malloc(size : LibC::SizeT) : Void*
    __awsm_allocates
    object = Awsm::Bindings::Runtime::Heap.allocate(size.to_u32!, atomic: false)
    oom(size) if object.null?
    object
  end

  # :nodoc:
  @[NoInline]
  def self.malloc_atomic(size : LibC::SizeT) : Void*
    __awsm_allocates
    object = Awsm::Bindings::Runtime::Heap.allocate(size.to_u32!, atomic: true)
    oom(size) if object.null?
    object
  end

  # :nodoc:
  # This does not count as allocating, although it does: the object did already when it
  # was new, and does not leave any garbage behind when it moves. So there is no need
  # to interrupt functions because of what they write to a growing buffer.
  @[NoInline]
  def self.realloc(pointer : Void*, size : LibC::SizeT) : Void*
    __awsm_boundary
    return malloc(size) if pointer.null?
    heap = Awsm::Bindings::Runtime::Heap
    block = heap.object_block(pointer.address.to_u32!)
    if block.null?
      Crystal::System.print_error "BUG: GC.realloc of memory from elsewhere\n"
      LibC.abort
    end
    old = block.value.size
    # What was not in use before has to be clear.
    if size <= old && size > old // 2
      (pointer.as(UInt8*) + size).clear(old &- size) unless block.value.atomic?
      return pointer
    end
    object = block.value.atomic? ? malloc_atomic(size) : malloc(size)
    object.copy_from(pointer, size < old ? size : old)
    heap.free(pointer)
    object
  end

  # :nodoc:
  @[NoInline]
  def self.oom(size : LibC::SizeT) : NoReturn
    # Nothing can be interrupted here.
    __awsm_boundary
    Awsm::Bindings::Runtime.interruptible = false
    Crystal::System.print_error "Out of memory: failed to allocate %llu bytes\n", size.to_u64!
    LibC.exit(1)
  end

  # Collects garbage now. Nothing happens while a resource is dropped, as this is
  # not possible then.
  def self.collect : Nil
    Awsm::Bindings::Runtime::Collector.collect
  end

  def self.enable : Nil
    Awsm::Bindings::Runtime::Collector.enable
  end

  def self.disable : Nil
    Awsm::Bindings::Runtime::Collector.disable
  end

  # :nodoc:
  def self.free(pointer : Void*) : Nil
    return if pointer.null?
    Awsm::Bindings::Runtime::Collector.remove_finalizer(pointer)
    Awsm::Bindings::Runtime::Heap.free(pointer)
  end

  # :nodoc:
  def self.is_heap_ptr(pointer : Void*) : Bool
    !Awsm::Bindings::Runtime::Heap.object_block(pointer.address.to_u32!).null?
  end

  # :nodoc:
  def self.add_finalizer(object : Reference) : Nil
    add_finalizer_impl(object)
  end

  private def self.add_finalizer_impl(object : T) : Nil forall T
    Awsm::Bindings::Runtime::Collector.add_finalizer(object.as(Void*), ->(pointer : Void*) { pointer.as(T).finalize; nil })
  end

  # :nodoc:
  def self.register_disappearing_link(pointer : Void**) : Nil
    Awsm::Bindings::Runtime::Collector.add_link(pointer)
  end

  # :nodoc:
  def self.current_thread_stack_bottom : {Void*, Void*}
    {Pointer(Void).null, Awsm::Bindings::Runtime.main_stack_end}
  end

  def self.stats : Stats
    heap = Awsm::Bindings::Runtime::Heap
    used = heap.live.to_u64 &+ heap.allocated
    Stats.new(
      heap_size: heap.size,
      free_bytes: used > heap.size ? 0_u64 : heap.size &- used,
      unmapped_bytes: 0_u64,
      bytes_since_gc: heap.allocated.to_u64,
      total_bytes: heap.total)
  end

  def self.prof_stats : ProfStats
    stats = self.stats
    ProfStats.new(
      heap_size: stats.heap_size,
      free_bytes: stats.free_bytes,
      unmapped_bytes: 0_u64,
      bytes_since_gc: stats.bytes_since_gc,
      bytes_before_gc: stats.total_bytes &- stats.bytes_since_gc,
      non_gc_bytes: 0_u64,
      gc_no: Awsm::Bindings::Runtime::Collector.collections,
      markers_m1: 0_u64,
      bytes_reclaimed_since_gc: 0_u64,
      reclaimed_bytes_before_gc: 0_u64,
      expl_freed_bytes_since_gc: 0_u64,
      obtained_from_os_bytes: stats.heap_size)
  end
end
