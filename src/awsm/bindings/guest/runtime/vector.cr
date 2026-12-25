module Awsm::Bindings::Runtime
  # :nodoc:
  # A list that the garbage collector does not have to know, and can use. All zeros
  # are an empty one.
  struct Vector(T)
    getter size : UInt32
    getter items : T*

    @capacity : UInt32

    def initialize
      @size = @capacity = 0_u32
      @items = Pointer(T).null
    end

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

    private def grow : Nil
      capacity = @capacity == 0 ? 256_u32 : @capacity &* 2
      items = LibC.realloc(@items.as(Void*), LibC::SizeT.new!(capacity &* sizeof(T))).as(T*)
      GC.oom(LibC::SizeT.new!(capacity)) if items.null?
      @items = items
      @capacity = capacity
    end
  end
end
