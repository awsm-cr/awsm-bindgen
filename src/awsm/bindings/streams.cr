module Awsm::Bindings
  # A `stream<T>`.
  #
  # One received from a component is read, by any one fiber at a time:
  #
  # ```
  # while numbers = stream.read
  #   sum += numbers.sum
  # end
  # ```
  #
  # To pass one to a component, say how to produce the elements. The block runs in
  # a fiber of its own once the stream was passed on, and the stream ends with it.
  # An exception in the block ends the store, as one in a host function does.
  #
  # ```
  # Stream(UInt8).new { |writer| writer.copy_from(io) }
  # ```
  #
  # A stream without element type is a `Stream(Nil)`.
  class Stream(T)
    @producer : Proc(StreamWriter(T), Nil)?
    @reader : Component::StreamReader?
    @lift : Proc(Component::Value, T)?

    # Creates a host-produced stream whose elements are written by *producer*
    # once the stream is lowered to a component.
    def initialize(&producer : StreamWriter(T) ->)
      @producer = producer
    end

    # A stream of the given elements.
    def self.of(items : Enumerable(U)) : Stream(U) forall U
      Stream(U).new { |writer| writer.write(items); nil }
    end

    # Wraps a component-provided *reader* and element lifting proc *lift*.
    protected def initialize(@reader : Component::StreamReader, @lift : Component::Value -> T)
    end

    # :nodoc:
    # Lifts an untyped component stream reader *value* using *lift* for each element.
    def self.lift(value : Component::Value?, &lift : Component::Value -> T) : self
      new(value.as(Component::StreamReader), lift)
    end

    # :nodoc:
    # The end to pass to a component.
    def lower(context : Context, &lower : T -> Component::Value) : Component::Value
      @reader.try { |reader| return reader }
      producer = @producer || raise Component::ValueError.new("the stream was passed on already")
      @producer = nil
      writer, reader = context.store.stream(Codec.element_type(T))
      typed = StreamWriter(T).new(writer, lower)
      context.produce("stream", writer) { producer.call(typed) }
      reader
    end

    # Waits for up to `max` elements. Returns nil at the end of the stream.
    def read(max : Int = Component::StreamReader::CHUNK) : Array(T)?
      items = reader.read(max) || return nil
      lift = @lift.not_nil!
      items.map { |item| lift.call(item) }
    end

    # Yields all remaining elements.
    def each(& : T ->) : Nil
      while items = read
        items.each { |item| yield item }
      end
    end

    # Like `#read`, for a stream of `UInt8`. Raises `Awsm::Component::ValueError`
    # for others.
    def read_bytes(max : Int = Component::StreamReader::CHUNK) : Bytes?
      reader.read_bytes(max)
    end

    # Reads a stream of `UInt8` to its end and returns the number of bytes.
    def copy_to(io : IO) : UInt64
      reader.copy_to(io)
    end

    # Tells the writer that nothing more will be read. Always close a stream that
    # is not read to its end: the store waits for it otherwise.
    def close : Nil
      @producer = nil
      @reader.try(&.close)
    end

    # Returns the underlying component reader, raising if this stream was not received from a component.
    private def reader : Component::StreamReader
      @reader || raise Component::ValueError.new("only streams received from a component can be read")
    end
  end

  # Takes the elements of a `Stream` that is passed to a component.
  #
  # ```
  # Stream(String).new do |writer|
  #   writer.send("hello")
  #   writer.write(["world", "!"])
  # end
  # ```
  class StreamWriter(T)
    # :nodoc:
    # Wraps a component stream *writer* and element lowering proc *lower*.
    def initialize(@writer : Component::StreamWriter, @lower : T -> Component::Value)
    end

    # Writes an element, waiting for the component to take it. Returns false when
    # the component closed the stream.
    def send(item : T) : Bool
      @writer.write([@lower.call(item)])
    end

    # Writes all elements, such as `Bytes` to a stream of `UInt8`. Returns false
    # when the component closed the stream before it took them all.
    def write(items : Enumerable(T)) : Bool
      return @writer.write(items) if items.is_a?(Bytes) && @writer.element == Component::Types::U8
      values = [] of Component::Value
      items.each { |item| values << @lower.call(item) }
      @writer.write(values)
    end

    # Copies the IO to a stream of `UInt8`. Returns false when the component closed
    # the stream before the IO ended.
    def copy_from(io : IO) : Bool
      @writer.copy_from(io)
    end

    # Waits until the component wants to read, so that nothing is produced in vain.
    # Returns false when it closed the stream.
    def wait_for_reader : Bool
      @writer.wait_for_reader
    end

    # Runs the block as soon as the component closes the stream. See
    # `Awsm::Component::StreamWriter#on_reader_gone`.
    def on_reader_gone(&block : ->) : Nil
      @writer.on_reader_gone(&block)
    end
  end

  # A `future<T>`.
  #
  # One received from a component is read once. To pass one to a component, say how
  # to get the value; the block runs in a fiber of its own once the future was
  # passed on.
  #
  # ```
  # Future(String).new { fetch(url) }
  # ```
  #
  # A future without payload is a `Future(Nil)`.
  class Future(T)
    @producer : Proc(T)?
    @reader : Component::FutureReader?
    @lift : Proc(Component::Value, T)?

    # Creates a host-produced future whose value is computed by *producer*
    # once the future is lowered to a component.
    def initialize(&producer : -> T)
      @producer = producer
    end

    # Wraps a component-provided *reader* and payload lifting proc *lift*.
    protected def initialize(@reader : Component::FutureReader, @lift : Component::Value -> T)
    end

    # :nodoc:
    # Lifts an untyped component future reader *value* using *lift* for its payload.
    def self.lift(value : Component::Value?, &lift : Component::Value -> T) : self
      new(value.as(Component::FutureReader), lift)
    end

    # :nodoc:
    # The end to pass to a component.
    def lower(context : Context, &lower : T -> Component::Value) : Component::Value
      @reader.try { |reader| return reader }
      producer = @producer || raise Component::ValueError.new("the future was passed on already")
      @producer = nil
      element = Codec.element_type(T)
      writer, reader = context.store.future(element)
      context.produce("future", writer) do
        value = lower.call(producer.call)
        writer.write(element ? value : nil)
      end
      reader
    end

    # Waits for the value. Raises `Awsm::Component::ValueError` if it was read
    # before, or if the component went away without providing it.
    def read : T
      reader = @reader || raise Component::ValueError.new("only futures received from a component can be read")
      value = reader.read
      raise Component::ValueError.new("the future has no value") if value.nil?
      @lift.not_nil!.call(value)
    end

    # Tells the writer that the value is not needed. Always close a future that is
    # not read: the store waits for it otherwise.
    def close : Nil
      @producer = nil
      @reader.try(&.close)
    end
  end
end
