module Awsm::Bindings
  # A `future<T>`.
  #
  # One that the component receives is read once. To pass one on, say how to get
  # the value; the block is called when the component waits for something or has
  # returned.
  #
  # ```
  # Future(String).new { summary }
  # ```
  #
  # A future without payload is a `Future(Nil)`.
  class Future(T)
    @producer : Proc(T)?
    @endpoint : Endpoint(T)?
    @handle = 0

    # Creates a component-produced future whose value is computed by *producer*
    # once the future is lowered and passed on.
    def initialize(&producer : -> T)
      @producer = producer
    end

    # :nodoc:
    # Wraps a received future *handle* and its typed *endpoint*.
    def initialize(@handle : Int32, @endpoint : Endpoint(T))
    end

    # :nodoc:
    # The end to pass on.
    def lower(endpoint : Endpoint(T)) : Int32
      return release if @endpoint
      producer = @producer || raise "the future was passed on already"
      @producer = nil
      reader, writer = endpoint.ends
      Task.provide { Future.send(writer, endpoint, producer) }
      reader
    end

    # Transfers ownership of the underlying future handle and clears `@handle`.
    private def release : Int32
      raise "the future was read, closed or passed on already" if @handle == 0
      handle = @handle
      @handle = 0
      handle
    end

    # Waits for the value. Raises if it was read before.
    def read : T
      endpoint = @endpoint || raise "only futures that the component received can be read"
      call = Call.new
      memory = call.allocate(endpoint.size)
      handle = release
      endpoint.receive(handle, memory, 1, call)
      endpoint.drop_readable(handle)
      value = endpoint.load(memory, call)
      call.free
      value
    end

    # Tells the writer that the value is not needed. Always close a future that is
    # neither read nor passed on, since the writer waits otherwise.
    def close : Nil
      @producer = nil
      @endpoint.try(&.drop_readable(release)) unless @handle == 0
    end

    # :nodoc:
    # Runs *producer* and writes its result to the writable future *handle* via *endpoint*.
    def self.send(handle : Int32, endpoint : Endpoint(T), producer : Proc(T)) : Nil
      call = Call.new
      memory = call.allocate(endpoint.size)
      endpoint.store(producer.call, memory, call)
      endpoint.send(handle, memory, 1, call)
      endpoint.drop_writable(handle)
      call.free
    end
  end
end
