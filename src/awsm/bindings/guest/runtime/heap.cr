lib LibC
  fun calloc(count : SizeT, size : SizeT) : Void*
end

lib LibIntrinsics
  fun wasm_memory_grow = "llvm.wasm.memory.grow.i32"(memory : UInt32, pages : UInt32) : Int32
end

module Awsm::Bindings::Runtime
  # :nodoc:
  # The memory of all objects.
  #
  # It consists of blocks. A small block has objects of the same size, with a bit for
  # each that says whether it is in use. Larger objects have blocks of their own.
  #
  # Objects are only freed by the collector, which finds out what is in use. So there
  # are no lists of free objects: allocating takes one bit after the other.
  module Heap
    # The size of a small block, and of what larger ones are a multiple of.
    UNIT = 1_u32 << UNIT_BITS

    # Log2 of `UNIT` (16 KiB blocks).
    UNIT_BITS = 14

    # The sizes of objects in small blocks. All are multiples of 16.
    SIZES = {16, 32, 48, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 640, 768, 896, 1024, 1344, 1632, 2048, 2720, 3264, 4096, 5456, 8192}

    # The size of the largest objects in small blocks.
    SMALL = 8192_u32

    # Up to this size, a table says which of `SIZES` to use.
    private TABLE_SIZE = 1024_u32

    # What WebAssembly allocates memory in.
    private PAGE_BITS = 16

    # Minimum number of WebAssembly pages to request when growing memory.
    private MIN_GROWTH = 4_u32

    # Maximum number of WebAssembly pages to request in a single heuristic growth step.
    private MAX_GROWTH = 256_u32

    # Collecting garbage is worth it after this many bytes. With `-Dgc_stress`, it is
    # done all the time, to find out whether it is right: after every few kilobytes, or
    # after as many bytes as `-Dgc_stress=BYTES` says.
    private MIN_THRESHOLD = {% if bytes = flag?(:gc_stress) %}
                              {{ (bytes == true ? 4096 : bytes).id }}_u32
                            {% else %}
                              4194304_u32
                            {% end %}

    # Metadata describing a contiguous range of heap units and its mark bitmap.
    struct Block
      # Starting linear memory address of this block.
      property start : UInt32

      # Number of `UNIT`-sized segments spanned by this block.
      property units : UInt32

      # The size of an object, or 0 for memory that is not in use.
      property size : UInt32

      # Number of objects that fit in this block.
      property count : UInt32

      # Reciprocal multiplier (ceil(2³² / size)) for fast index division, or 0 for single-object blocks.
      property inverse : UInt32

      # Whether objects have no references.
      property? atomic : Bool

      # Whether everything is still 0.
      property? fresh : Bool

      # The part of `bits` to allocate from next.
      property position : UInt32

      # Pointer to the next block in a free list or cache list.
      property next : Block*

      # Which objects are in use.
      @bits : StaticArray(UInt64, 16)

      # Initializes a free block descriptor starting at *start* spanning *units* units.
      def initialize(@start, @units, @fresh)
        @size = @count = @inverse = @position = 0_u32
        @atomic = false
        @next = Pointer(Block).null
        @bits = StaticArray(UInt64, 16).new(0_u64)
      end

      # Returns a pointer to the 1024-bit mark bitmap for this block.
      def bits : UInt64*
        pointerof(@bits).as(UInt64*)
      end

      # Returns the total byte size of this block.
      def bytes : UInt32
        @units << UNIT_BITS
      end

      # Configures this block to hold *count* objects of *size* bytes with the given *atomic* flag.
      def prepare(@size : UInt32, @count : UInt32, @atomic : Bool) : Nil
        @inverse = @count == 1 ? 0_u32 : UInt32::MAX.unsafe_div(size) &+ 1
        @next = Pointer(Block).null
        clear
      end

      # Says that no object is in use.
      def clear : Nil
        @position = 0_u32
        bits.clear(16)
      end

      # The number of the object that an address is in.
      @[AlwaysInline]
      def index(address : UInt32) : UInt32
        (((address &- @start).to_u64! &* @inverse) >> 32).to_u32!
      end

      # The bits of the objects from `position * 64` that are free.
      def free(position : UInt32) : UInt64
        first = position << 6
        return 0_u64 if first >= @count
        left = @count &- first
        free = ~bits[position]
        left < 64 ? free & ((1_u64 << left) &- 1) : free
      end
    end

    # Where objects of some size come from.
    struct Cache
      # Object size class served by this cache.
      property size : UInt32

      # Whether objects in this cache are pointer-free (atomic).
      property? atomic : Bool

      # Bitmask of currently free slots in the active 64-object window.
      property free : UInt64

      # Linear memory address of the first slot in the active 64-object window.
      property base : UInt32

      # Whether the active block's memory is guaranteed to be zeroed.
      property? fresh : Bool

      # Active block currently supplying objects to this cache.
      property block : Block*

      # Linked list of partially free blocks waiting to be scanned by this cache.
      property blocks : Block*

      # Initializes an empty size-class cache for *size* and *atomic*.
      def initialize(@size, @atomic)
        @free = 0_u64
        @base = 0_u32
        @fresh = false
        @block = @blocks = Pointer(Block).null
      end
    end

    # All blocks by address, in tables for 4 MiB each.
    @@tables = uninitialized StaticArray(Block**, 1024)
    @@classes = uninitialized StaticArray(UInt8, 65)
    @@caches = uninitialized StaticArray(Cache, 56)

    # Blocks that are not in use, and unused memory for the description of blocks.
    @@free = uninitialized Block*
    @@spare = uninitialized Block*

    # The lowest and highest units.
    @@first = 0_u32
    @@last = 0_u32

    # How much was allocated since the last collection, and after how much there is
    # the next one.
    @@allocated = 0_u32
    @@threshold = 0_u32

    # Total heap size in bytes obtained from WebAssembly linear memory.
    class_getter size = 0_u64

    # Cumulative bytes allocated across the lifetime of the heap.
    class_getter total = 0_u64

    # Bytes of live objects surviving the most recent collection.
    class_getter live = 0_u32

    # Returns bytes allocated since the last garbage collection.
    def self.allocated : UInt32
      @@allocated
    end

    # Initializes size-class lookup tables, caches, and the initial collection threshold.
    def self.init : Nil
      @@threshold = MIN_THRESHOLD
      @@first = UInt32::MAX
      number = 0
      {% for size, i in SIZES %}
        @@caches.to_unsafe[{{i * 2}}] = Cache.new({{size}}_u32, false)
        @@caches.to_unsafe[{{i * 2 + 1}}] = Cache.new({{size}}_u32, true)
        while number <= 64 && number << 4 <= {{size}}
          @@classes.to_unsafe[number] = {{i}}_u8
          number &+= 1
        end
      {% end %}
    end

    # Returns the `Cache*` corresponding to *size* and *atomic*.
    @[AlwaysInline]
    private def self.cache(size : UInt32, atomic : Bool) : Cache*
      number = if size <= TABLE_SIZE
                 @@classes.to_unsafe[(size &+ 15) >> 4].to_i32!
               else
                 larger_class(size)
               end
      @@caches.to_unsafe + (number &* 2 &+ (atomic ? 1 : 0))
    end

    # Finds the size-class index for small objects larger than `TABLE_SIZE`.
    private def self.larger_class(size : UInt32) : Int32
      number = 20
      while @@caches.to_unsafe[number &* 2].size < size
        number &+= 1
      end
      number
    end

    # Returns memory for an object, which is all zeros unless it is atomic. Returns
    # null if there is no more.
    @[AlwaysInline]
    def self.allocate(size : UInt32, atomic : Bool) : Void*
      return allocate_large(size, atomic) if size > SMALL
      cache = cache(size, atomic)
      if cache.value.free == 0
        return Pointer(Void).null unless refill(cache)
      end
      free = cache.value.free
      cache.value.free = free & (free &- 1)
      address = cache.value.base &+ free.trailing_zeros_count.to_u32! &* cache.value.size
      object = Pointer(Void).new(address.to_u64!)
      clear(address, cache.value.size) unless atomic || cache.value.fresh?
      object
    end

    # Zeroes *size* bytes at *address*, unrolling small 16-byte-aligned objects.
    @[AlwaysInline]
    private def self.clear(address : UInt32, size : UInt32) : Nil
      object = Pointer(UInt64).new(address.to_u64!)
      if size > 128
        object.as(UInt8*).clear(size)
      else
        i = 0_u32
        while i < size
          object[0] = 0_u64
          object[1] = 0_u64
          object += 2
          i &+= 16
        end
      end
    end

    # Finds free objects. Returns false if there is no memory.
    @[NoInline]
    private def self.refill(cache : Cache*) : Bool
      loop do
        block = cache.value.block
        unless block.null?
          while (position = block.value.position) << 6 < block.value.count
            block.value.position = position &+ 1
            free = block.value.free(position)
            next if free == 0
            cache.value.free = free
            cache.value.base = block.value.start &+ (position << 6) &* block.value.size
            cache.value.fresh = block.value.fresh?
            count(free.popcount.to_u32! &* block.value.size)
            return true
          end
        end
        if (block = cache.value.blocks).null?
          block = take(1_u32)
          return false if block.null?
          size = cache.value.size
          block.value.prepare(size, UNIT.unsafe_div(size), cache.value.atomic?)
        else
          cache.value.blocks = block.value.next
        end
        cache.value.block = block
      end
    end

    # Allocates a dedicated multi-unit block for an object larger than `SMALL`.
    @[NoInline]
    private def self.allocate_large(size : UInt32, atomic : Bool) : Void*
      return Pointer(Void).null if size > UInt32::MAX - UNIT
      units = (size &+ UNIT &- 1) >> UNIT_BITS
      block = take(units)
      return Pointer(Void).null if block.null?
      count(units << UNIT_BITS)
      block.value.prepare(units << UNIT_BITS, 1_u32, atomic)
      object = Pointer(UInt8).new(block.value.start.to_u64!)
      object.clear(units << UNIT_BITS) unless atomic || block.value.fresh?
      object.as(Void*)
    end

    # Accounts for *bytes* allocated and flags a GC safepoint if the threshold is reached.
    private def self.count(bytes : UInt32) : Nil
      @@allocated = @@allocated > UInt32::MAX &- bytes ? UInt32::MAX : @@allocated &+ bytes
      @@total &+= bytes
      Machine.due = 1 if @@allocated >= @@threshold
    end

    # Collects garbage if it is time for that and possible.
    def self.collect? : Bool
      @@allocated >= @@threshold && Collector.collect
    end

    # Takes a block of the given size from the free ones, or gets more memory.
    # Returns null if there is no more.
    private def self.take(units : UInt32) : Block*
      block = find(units)
      block = find(units) if block.null? && grow(units)
      block
    end

    # Finds and splits a free block of at least *units* units, or returns null.
    private def self.find(units : UInt32) : Block*
      link = pointerof(@@free)
      until (block = link.value).null?
        if block.value.units >= units
          rest = block.value.units &- units
          if rest == 0
            link.value = block.value.next
            return block
          end
          # The end is what is taken, so that the rest stays in its place.
          block.value.units = rest
          return add(block.value.start &+ (rest << UNIT_BITS), units, block.value.fresh?)
        end
        link = block.as(UInt8*).+(offsetof(Block, @next)).as(Block**)
      end
      Pointer(Block).null
    end

    # Describes a block.
    private def self.add(start : UInt32, units : UInt32, fresh : Bool) : Block*
      block = @@spare
      if block.null?
        block = LibC.malloc(LibC::SizeT.new!(sizeof(Block))).as(Block*)
        GC.oom(LibC::SizeT.new!(sizeof(Block))) if block.null?
      else
        @@spare = block.value.next
      end
      block.value = Block.new(start, units, fresh)
      register(block, start, units)
      block
    end

    # Lets addresses lead to a block.
    private def self.register(block : Block*, start : UInt32, units : UInt32) : Nil
      unit = start >> UNIT_BITS
      last = unit &+ units
      while unit < last
        table = @@tables.to_unsafe + (unit >> 8)
        if table.value.null?
          table.value = LibC.calloc(LibC::SizeT.new!(256), LibC::SizeT.new!(sizeof(Block*))).as(Block**)
          GC.oom(LibC::SizeT.new!(1024)) if table.value.null?
        end
        table.value[unit & 255] = block
        unit &+= 1
      end
    end

    # Lets garbage be collected as soon as possible, as memory is running out, unless
    # there is not much yet.
    private def self.want_collection : Nil
      return if @@allocated < @@threshold >> 2
      @@allocated = @@threshold
      Machine.due = 1
    end

    # Gets more memory, with a free block of at least *units*.
    private def self.grow(units : UInt32) : Bool
      pages = (units &+ 3) >> 2
      growth = (@@size >> (PAGE_BITS + 2)).to_u32!.clamp(MIN_GROWTH, MAX_GROWTH)
      old = pages < growth ? LibIntrinsics.wasm_memory_grow(0, growth) : -1
      if old == -1
        want_collection if pages < growth
        growth = pages
        old = LibIntrinsics.wasm_memory_grow(0, growth)
        return false if old == -1
      end
      # The very last address is the end of nothing.
      return false if old.to_u32! &+ growth > 0xffff_u32
      start = old.to_u32! << PAGE_BITS
      # Global variables may have numbers that look like addresses in new memory. What
      # they seem to refer to would never be collected, so it is left out, if there is a
      # large enough part without. Get some more to find one, but not without end.
      last = start &+ (growth << PAGE_BITS)
      needed = units << UNIT_BITS
      most = pages &* 3
      while (missing = missing(start, last, needed)) > 0 && growth < most
        more = (missing &+ 0xffff) >> PAGE_BITS
        break if last >> PAGE_BITS &+ more > 0xffff_u32 || LibIntrinsics.wasm_memory_grow(0, more) == -1
        growth &+= more
        last = start &+ (growth << PAGE_BITS)
      end
      if missing > 0
        offer(start, last)
      else
        each_part(start, last) { |from, to| offer(from, to) }
      end
      @@size &+= growth.to_u64! << PAGE_BITS
      first = old.to_u32! << (PAGE_BITS - UNIT_BITS)
      @@first = first if first < @@first
      @@last = first &+ (growth << 2) if first &+ (growth << 2) > @@last
      true
    end

    # Yields the parts of new memory that no global variable seems to refer to. If it looks
    # like that, it always will: the C library knows where memory ended before, for example.
    private def self.each_part(start : UInt32, last : UInt32, & : UInt32, UInt32 ->) : Nil
      while start < last
        used = Collector.mentioned(start, last) & ~(UNIT &- 1)
        yield start, used if used > start
        start = used &+ UNIT
      end
    end

    # How many bytes the last of these parts is short of *needed*, or 0 if any is as large.
    private def self.missing(start : UInt32, last : UInt32, needed : UInt32) : UInt32
      size = 0_u32
      each_part(start, last) do |from, to|
        return 0_u32 if to &- from >= needed
        size = to == last ? to &- from : 0_u32
      end
      needed &- size
    end

    # Adds a free block.
    private def self.offer(from : UInt32, to : UInt32) : Nil
      block = add(from, (to &- from) >> UNIT_BITS, true)
      block.value.next = @@free
      @@free = block
    end

    # The block that an address is in, or null.
    @[AlwaysInline]
    def self.block(address : UInt32) : Block*
      table = @@tables.to_unsafe[address >> (UNIT_BITS + 8)]
      table.null? ? Pointer(Block).null : table[(address >> UNIT_BITS) & 255]
    end

    # The block with an object, or null for anything else.
    def self.object_block(address : UInt32) : Block*
      block = block(address)
      block.null? || block.value.size == 0 || block.value.index(address) >= block.value.count ? Pointer(Block).null : block
    end

    # The lowest address, and how far it is to the highest one.
    def self.range : {UInt32, UInt32}
      return {0_u32, 0_u32} if @@size == 0
      {@@first << UNIT_BITS, (@@last &- @@first) << UNIT_BITS}
    end

    # Frees an object. Memory of small ones is not always used again before the next
    # collection.
    def self.free(object : Void*) : Nil
      address = object.address.to_u32!
      block = object_block(address)
      return if block.null?
      if block.value.count == 1
        @@allocated = @@allocated > block.value.bytes ? @@allocated &- block.value.bytes : 0_u32
        release(block)
        block.value.next = @@free
        @@free = block
        return
      end
      index = block.value.index(address)
      bit = 1_u64 << (index & 63)
      cache = cache(block.value.size, block.value.atomic?)
      if cache.value.block == block && cache.value.base == block.value.start &+ (index & ~63_u32) &* block.value.size
        cache.value.free = cache.value.free | bit unless cache.value.fresh? && !block.value.atomic?
      else
        block.value.bits[index >> 6] &= ~bit
      end
    end

    # Marks a block as unused.
    private def self.release(block : Block*) : Nil
      block.value.size = 0_u32
      block.value.count = 0_u32
      block.value.fresh = false
    end

    # The size that an object could have without being moved.
    def self.capacity(object : Void*) : UInt32
      block = object_block(object.address.to_u32!)
      block.null? ? 0_u32 : block.value.size
    end

    # Yields all blocks that are in use, or all.
    private def self.each_block(& : Block* ->) : Nil
      unit = @@first
      while unit < @@last
        block = block(unit << UNIT_BITS)
        if block.null?
          # This belongs to someone else.
          unit &+= 1
        else
          # The block may be gone afterwards.
          unit &+= block.value.units
          yield block
        end
      end
    end

    # Forgets which objects are in use.
    def self.start_marking : Nil
      each_block { |block| block.value.clear unless block.value.size == 0 }
      i = 0
      while i < 56
        cache = @@caches.to_unsafe + i
        cache.value.free = 0_u64
        cache.value.block = cache.value.blocks = Pointer(Block).null
        i &+= 1
      end
    end

    # Frees all blocks without objects that are in use.
    def self.finish_marking : Nil
      live = 0_u32
      before = Pointer(Block).null
      @@free = Pointer(Block).null
      each_block do |block|
        if block.value.size != 0
          used = used(block)
          if used > 0
            live &+= used &* block.value.size
            block.value.fresh = false
            reuse(block) if used < block.value.count
            before = Pointer(Block).null
            next
          end
          release(block)
        end
        # Free blocks next to each other become one.
        if !before.null? && before.value.start &+ before.value.bytes == block.value.start
          before.value.units = before.value.units &+ block.value.units
          before.value.fresh = before.value.fresh? && block.value.fresh?
          register(before, block.value.start, block.value.units)
          block.value.next = @@spare
          @@spare = block
        else
          block.value.next = @@free
          @@free = block
          before = block
        end
      end
      @@live = live
      @@allocated = 0_u32
      @@threshold = live > MIN_THRESHOLD && !{{ flag?(:gc_stress) }} ? live : MIN_THRESHOLD
    end

    # Lets free objects of a block be allocated.
    private def self.reuse(block : Block*) : Nil
      cache = cache(block.value.size, block.value.atomic?)
      block.value.next = cache.value.blocks
      cache.value.blocks = block
    end

    # Counts the number of marked (live) objects in *block*.
    private def self.used(block : Block*) : UInt32
      used = 0_u32
      i = 0
      while i < 16
        used &+= block.value.bits[i].popcount.to_u32!
        i &+= 1
      end
      used
    end
  end
end
