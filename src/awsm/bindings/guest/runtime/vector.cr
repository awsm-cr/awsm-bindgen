module Awsm::Bindings::Runtime
  # :nodoc:
  # A list that the garbage collector does not have to know, and can use. All zeros
  # are an empty one.
  struct Vector(T)
    # Returns the number of elements currently stored in the vector.
    getter size : UInt32

    # Returns a raw pointer to the underlying C-heap element buffer.
    getter items : T*

    @capacity : UInt32

    # Initializes an empty vector with no allocated backing storage.
    def initialize
      @size = @capacity = 0_u32
      @items = Pointer(T).null
    end

    # Appends *item* to the vector, growing the C-heap buffer if needed.
    def push(item : T) : Nil
      grow if @size == @capacity
      @items[@size] = item
      @size &+= 1
    end

    # The last item. There has to be one.
    def pop : T
      @size &-= 1
      @items[@size]
    end

    # Returns true if the vector contains no elements.
    def empty? : Bool
      @size == 0
    end

    # Yields all items, and keeps those for which the block returns true.
    def select!(& : T -> Bool) : Nil
      kept = 0_u32
      count = @size
      i = 0_u32
      while i < count
        item = @items[i]
        if yield item
          @items[kept] = item
          kept &+= 1
        end
        i &+= 1
      end
      @size = kept
    end

    # Doubles the vector's C-heap capacity (starting at 256 elements).
    private def grow : Nil
      capacity = @capacity == 0 ? 256_u32 : @capacity &* 2
      items = LibC.realloc(@items.as(Void*), LibC::SizeT.new!(capacity &* sizeof(T))).as(T*)
      GC.oom(LibC::SizeT.new!(capacity)) if items.null?
      @items = items
      @capacity = capacity
    end
  end
end
