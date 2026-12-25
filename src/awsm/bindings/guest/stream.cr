module Awsm::Bindings
  # A `stream<T>`.
  #
  # One that the component receives is read until it ends:
  #
  # ```
  # while numbers = stream.read
  #   sum += numbers.sum
  # end
  # ```
  #
  # To pass one on, give a block that returns the next elements each time it is
  # called, and nil at the end. It is first called when the component waits for
  # something or has returned, and then whenever its elements were taken.
  #
  # ```
  # rows = 0
  # Stream(UInt8).new { "row #{rows += 1}\n".to_slice if rows < 3 }
  # ```
  #
  # `on_close` is called when no more elements are needed, whether they ended or the
  # other side closed the stream. Streams that the block reads have to be closed
  # there, or their writers wait forever:
  #
  # ```
  # Stream(UInt8).new(on_close: -> { input.close }) { input.read_bytes.try(&.map(&.+(1))) }
  # ```
  #
  # A stream without element type is a `Stream(Nil)`.
  class Stream(T)
    # The number of elements that are read at once unless told otherwise.
    CHUNK = 4096

    @producer : Proc(Array(T) | Slice(T) | Nil)?
    @on_close : Proc(Nil)?
    @endpoint : Endpoint(T)?
    @handle = 0

    def initialize(*, on_close : Proc(_)? = nil, &producer : -> Array(T) | Slice(T) | Nil)
      @producer = producer
      # WebAssembly checks what indirect calls return, so a function that returns
      # something cannot stand in for one that does not.
      @on_close = -> { on_close.call; nil } if on_close
    end

    # A stream of the given elements.
    def self.of(items : Array(U) | Slice(U)) : Stream(U) forall U
      rest = items.as(Array(U) | Slice(U) | Nil)
      Stream(U).new do
        items = rest
        rest = nil
        items
      end
    end

    # :nodoc:
    def initialize(@handle : Int32, @endpoint : Endpoint(T))
    end

    # :nodoc:
    # The end to pass on.
    def lower(endpoint : Endpoint(T)) : Int32
      return release if @endpoint
      producer = @producer || raise "the stream was passed on already"
      @producer = nil
      reader, writer = endpoint.ends
      Task.current.add(StreamProducer(T).new(writer, endpoint, producer, @on_close))
      reader
    end

    private def release : Int32
      raise "the stream was read to its end, closed or passed on already" if @handle == 0
      handle = @handle
      @handle = 0
      handle
    end

    # Waits for up to `max` elements. Returns nil at the end of the stream.
    def read(max : Int32 = CHUNK) : Array(T)?
      receive(max) do |items, count, endpoint, call|
        Array(T).new(count) { |i| endpoint.load(items + i * endpoint.size, call) }
      end
    end

    # Like `#read`, for a stream of `UInt8`.
    def read_bytes(max : Int32 = CHUNK) : Bytes?
      {% raise "only a Stream(UInt8) has bytes" unless T == UInt8 %}
      receive(max) { |items, count| Bytes.new(count) { |i| items[i] } }
    end

    # Yields all remaining elements.
    def each(& : T ->) : Nil
      while items = read
        items.each { |item| yield item }
      end
    end

    # Tells the writer that nothing more will be read. Always close a stream that
    # is neither read to its end nor passed on, since the writer waits otherwise.
    def close : Nil
      @on_close.try(&.call) if @producer
      @producer = nil
      @endpoint.try(&.drop_readable(release)) unless @handle == 0
    end

    # Yields the memory with elements and their number.
    private def receive(max : Int32, & : UInt8*, Int32, Endpoint(T), Call -> U) : U? forall U
      endpoint = @endpoint || raise "only streams that the component received can be read"
      raise ArgumentError.new("cannot read #{max} elements") unless max > 0
      call = Call.new
      items = call.allocate(max.to_i64 * endpoint.size)
      result = nil
      until result || @handle == 0
        status = endpoint.receive(@handle, items, max)
        count = status.to_u32!.>>(Endpoint::COUNT).to_i32!
        result = yield items, count, endpoint, call if count > 0
        close unless status & 0xf == Endpoint::COMPLETED
      end
      call.free
      result
    end
  end

  # :nodoc:
  class StreamProducer(T) < Task::Producer
    getter handle : Int32
    @items = Pointer(UInt8).null
    @rest = 0
    @call : Call?

    def initialize(@handle : Int32, @endpoint : Endpoint(T), @producer : Proc(Array(T) | Slice(T) | Nil), @on_close : Proc(Nil)?)
    end

    def produce : Bool
      loop do
        return finish if @rest == 0 && !prepare
        result = @endpoint.write(@handle, @items, @rest)
        return true if result == Task::BLOCKED
        return finish unless advance(result)
      end
    end

    def taken(result : Int32) : Bool
      advance(result) ? produce : finish
    end

    # Puts the next elements into memory. Returns false at the end.
    private def prepare : Bool
      while items = @producer.call
        next if items.empty?
        @call.try(&.free)
        @call = call = Call.new
        @rest = items.size
        @items = store(items, call)
        return true
      end
      false
    end

    private def store(items : Array(T) | Slice(T), call : Call) : UInt8*
      {% if T == UInt8 %}
        items.to_unsafe
      {% else %}
        size = @endpoint.size
        memory = call.allocate(items.size.to_i64 * size)
        items.each_with_index { |item, i| @endpoint.store(item, memory + i * size, call) }
        memory
      {% end %}
    end

    # Returns whether the other side may take more.
    private def advance(result : Int32) : Bool
      count = result.to_u32!.>>(Endpoint::COUNT).to_i32!
      @rest -= count
      @items += count * @endpoint.size
      result & 0xf == Endpoint::COMPLETED
    end

    private def finish : Bool
      @endpoint.drop_writable(@handle)
      @call.try(&.free)
      @call = nil
      @on_close.try(&.call)
      false
    end
  end
end
