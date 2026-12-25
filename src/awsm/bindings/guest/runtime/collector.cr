lib LibC
  $__global_base : UInt8
  $__heap_base : UInt8
end

module Awsm::Bindings::Runtime
  # :nodoc:
  # Finds out which objects are in use.
  #
  # It looks for what might be addresses of objects in all global variables and in the
  # stacks of all fibers, and then in the objects themselves. Variables of
  # functions are on the stacks, too, since it only runs while everything is
  # interrupted.
  module Collector
    # A function to call for an object before it is freed.
    private record Finalizer, object : UInt32, function : Void* -> Nil

    # What the collector must not mistake for a reference is stored inverted.
    private MASK = UInt32::MAX

    # Objects whose content was not looked at yet: address and size.
    @@pending = uninitialized Vector({UInt32, UInt32})

    @@finalizers = uninitialized Vector(Finalizer)

    # Finalizers of objects that are not in use, to be called.
    @@ready = uninitialized Vector(Finalizer)

    # Variables with references that do not keep objects alive.
    @@links = uninitialized Vector(UInt32)

    @@base = 0_u32
    @@size = 0_u32
    @@disabled = 0

    class_getter collections = 0_u64

    # Collects garbage if that is possible. Returns false if it is not.
    def self.collect : Bool
      return false unless @@disabled == 0 && Runtime.interruptible?
      # At the very start, there is no fiber yet that could be interrupted.
      return false unless Thread.current?.try(&.@main_fiber)
      Runtime.collecting = true
      __awsm_collect
      true
    end

    def self.enable : Nil
      raise "GC is not disabled" if @@disabled == 0
      @@disabled &-= 1
    end

    def self.disable : Nil
      @@disabled &+= 1
    end

    # Called when everything is interrupted.
    def self.run : Nil
      @@collections &+= 1
      @@base, @@size = Heap.range
      Heap.start_marking
      mark_all(pointerof(LibC.__global_base).address.to_u32!, pointerof(LibC.__heap_base).address.to_u32!)
      Fiber.unsafe_each { |fiber| fiber.each_stack_part { |from, to| mark_stack(from, to) } }
      mark_ready
      follow
      clear_links
      find_garbage
      forget_links
      Heap.finish_marking
    end

    # Marks the objects that a range of memory refers to.
    private def self.mark_all(from : UInt32, to : UInt32) : Nil
      address = (from &+ 3) & ~3_u32
      while address < to
        mark(Pointer(UInt32).new(address.to_u64!).value)
        address &+= 4
      end
    end

    # Marks the objects that variables refer to. Loops that go backwards start with the
    # address after an object, and that may be the only one there is.
    private def self.mark_stack(from : UInt32, to : UInt32) : Nil
      address = (from &+ 3) & ~3_u32
      while address < to
        value = Pointer(UInt32).new(address.to_u64!).value
        mark(value)
        # The sizes of all objects are multiples of 16.
        mark(value &- 1) if value & 15 == 0
        address &+= 4
      end
    end

    @[AlwaysInline]
    private def self.mark(address : UInt32) : Nil
      mark_object(address) if address &- @@base < @@size
    end

    private def self.mark_object(address : UInt32) : Nil
      block = Heap.block(address)
      return if block.null? || block.value.size == 0
      index = block.value.index(address)
      return if index >= block.value.count
      bits = block.value.bits + (index >> 6)
      bit = 1_u64 << (index & 63)
      return if bits.value & bit != 0
      bits.value |= bit
      @@pending.push({block.value.start &+ index &* block.value.size, block.value.size}) unless block.value.atomic?
    end

    private def self.marked?(address : UInt32) : Bool
      block = Heap.object_block(address)
      return false if block.null?
      index = block.value.index(address)
      block.value.bits[index >> 6] & (1_u64 << (index & 63)) != 0
    end

    # Marks everything that marked objects refer to.
    private def self.follow : Nil
      until @@pending.empty?
        address, size = @@pending.pop
        mark_all(address, address &+ size)
      end
    end

    # Calls that are left from last time.
    private def self.mark_ready : Nil
      i = 0_u32
      while i < @@ready.size
        mark(@@ready.items[i].object ^ MASK)
        i &+= 1
      end
    end

    # Clears variables whose objects are not in use. That includes variables in objects
    # that are not in use either, as finalizers may still see them.
    private def self.clear_links : Nil
      @@links.select! do |link|
        address = link ^ MASK
        # The object with the variable was freed.
        next false unless Heap.block(address).null? || !Heap.object_block(address).null?
        variable = Pointer(UInt32).new(address.to_u64!)
        kept = marked?(variable.value)
        variable.value = 0_u32 unless kept
        kept
      end
    end

    # Forgets variables in objects that are about to be freed.
    private def self.forget_links : Nil
      @@links.select! do |link|
        address = link ^ MASK
        Heap.block(address).null? || marked?(address)
      end
    end

    # Objects with finalizers stay until these were called, and so does everything that
    # they refer to. When they refer to each other, those that others refer to
    # have to wait.
    private def self.find_garbage : Nil
      i = 0_u32
      while i < @@finalizers.size
        address = @@finalizers.items[i].object ^ MASK
        unless marked?(address)
          block = Heap.block(address)
          mark_all(address, address &+ block.value.size) unless block.value.atomic?
          follow
        end
        i &+= 1
      end
      @@finalizers.select! do |finalizer|
        kept = marked?(finalizer.object ^ MASK)
        @@ready.push(finalizer) unless kept
        kept
      end
      mark_ready
      follow
    end

    def self.add_finalizer(object : Void*, function : Void* -> Nil) : Nil
      @@finalizers.push(Finalizer.new(object.address.to_u32! ^ MASK, function))
    end

    def self.remove_finalizer(object : Void*) : Nil
      return if @@finalizers.empty?
      hidden = object.address.to_u32! ^ MASK
      @@finalizers.select! { |finalizer| finalizer.object != hidden }
    end

    def self.add_link(variable : Void**) : Nil
      @@links.push(variable.address.to_u32! ^ MASK)
    end

    def self.finalizers? : Bool
      !@@ready.empty?
    end

    # Calls the finalizers of objects that are no longer in use.
    def self.finalize : Nil
      until @@ready.empty?
        finalizer = @@ready.pop
        begin
          finalizer.function.call(Pointer(Void).new((finalizer.object ^ MASK).to_u64!))
        rescue error
          Crystal::System.print_exception "Unhandled exception in a finalizer", error
        end
      end
    end
  end
end
