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

    # Creates a component-produced stream that invokes *producer* for each chunk
    # of elements and optionally runs *on_close* when the stream ends or is closed.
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
    # Wraps a received stream *handle* and its typed *endpoint*.
    def initialize(@handle : Int32, @endpoint : Endpoint(T))
    end

    # :nodoc:
    # The end to pass on.
    def lower(endpoint : Endpoint(T)) : Int32
      return release if @endpoint
      producer = @producer || raise "the stream was passed on already"
      @producer = nil
      reader, writer = endpoint.ends
      on_close = @on_close
      Task.provide { StreamProducer(T).new(writer, endpoint, producer, on_close).run }
      reader
    end

    # Transfers ownership of the underlying stream handle and clears `@handle`.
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
        status = endpoint.receive(@handle, items, max, call)
        count = status.to_u32!.>>(Endpoint::COUNT).to_i32!
        result = yield items, count, endpoint, call if count > 0
        close unless status & 0xf == Endpoint::COMPLETED
      end
      call.free
      result
    end
  end

  # :nodoc:
  # Writes the elements of a stream that was passed on.
  class StreamProducer(T)
    # Creates a producer driving the writable *handle* via *endpoint* using *producer* and *on_close*.
    def initialize(@handle : Int32, @endpoint : Endpoint(T), @producer : Proc(Array(T) | Slice(T) | Nil), @on_close : Proc(Nil)?)
    end

    # Pulls chunks from the producer proc and writes them until exhausted or closed by the reader.
    def run : Nil
      while items = @producer.call
        next if items.empty?
        call = Call.new
        taken = write(store(items, call), items.size, call)
        call.free
        break unless taken
      end
      @endpoint.drop_writable(@handle)
      @on_close.try(&.call)
    end

    # Returns false if the other side needs no more.
    private def write(items : UInt8*, count : Int32, call : Call) : Bool
      until count == 0
        result = @endpoint.send(@handle, items, count, call)
        taken = result.to_u32!.>>(Endpoint::COUNT).to_i32!
        count -= taken
        items += taken * @endpoint.size
        return false unless result & 0xf == Endpoint::COMPLETED
      end
      true
    end

    # Serializes *items* into linear memory owned by *call* and returns the buffer pointer.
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
  end
end
