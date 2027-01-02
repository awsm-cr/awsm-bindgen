{% skip_file unless flag?(:wasm32) %}

require "./preview3_library"

module Awsm::Bindings::Runtime::Sockets
  # :nodoc:
  # Sockets of WASI 0.3, for worlds with asynchronous functions. What takes long is a subtask, or a
  # stream or future that is read or written. Those are given up when nobody waits for
  # them any more, so that no socket keeps a task from ending.
  module Preview3
    # How large what the host stores is at most, and what it reads. This is not on the stack
    # because the host may still use it when an exception has ended the function.
    private MEMORY = 64

    # An `error-code` of `wasi:sockets/types`.
    private ERRORS = [
      Errno::EACCES, Errno::EOPNOTSUPP, Errno::EINVAL, Errno::ENOMEM, Errno::ETIMEDOUT, Errno::EINVAL,
      Errno::EADDRNOTAVAIL, Errno::EADDRINUSE, Errno::EHOSTUNREACH, Errno::ECONNREFUSED, Errno::EPIPE,
      Errno::ECONNRESET, Errno::ECONNABORTED, Errno::EMSGSIZE,
    ]

    # An `error-code` of `wasi:sockets/ip-name-lookup`.
    private NAME_ERRORS = [Errno::EACCES.value.to_i32, Errno::EINVAL.value.to_i32, LibC::EAI_NONAME, LibC::EAI_AGAIN, LibC::EAI_FAIL]

    # Allocates a GC-managed `MEMORY`-byte buffer for async host parameter/result exchange.
    def self.memory : UInt8*
      GC.malloc(MEMORY).as(UInt8*)
    end

    # Reads whether a `result` is an error, whose place `alignment` decides.
    def self.error(result : UInt8*, alignment : Int32 = 4) : Errno
      return Errno::NONE if result.value == 0
      failure = result + alignment
      return ERRORS[failure.value] if failure.value < ERRORS.size
      free_text(failure)
      Errno::EIO
    end

    # An error that has no name may have a text.
    private def self.free_text(failure : UInt8*) : Nil
      return if failure[4] == 0
      text = (failure + 8).as(Int32*)
      Memory.free(Memory.pointer(text[0]), text[1])
    end

    # Waits for a call of an asynchronous function. Returns false if that was given up, because
    # `timeout` is over or the socket is being closed.
    def self.finish(status : Int32, signal : Signal, timeout : Time::Span?, *memory : UInt8*) : Bool
      return true if status & 0xf == Task::RETURNED
      subtask = status >> 4
      done = Task.wait_for(subtask, signal, timeout, *memory) { Intrinsics.subtask_cancel(subtask) }
      Intrinsics.subtask_drop(subtask)
      done == Task::RETURNED
    end

    # Addresses for a name, or an error.
    def self.resolve(name : String, timeout : Time::Span?) : Array(Address) | Int32 | Nil
      result = memory
      return unless finish(Lookup.resolve(name, name.bytesize, result), Signal.new, timeout, name.to_unsafe, result)
      unless result.value == 0
        code = result[4]
        return NAME_ERRORS[code] if code < NAME_ERRORS.size
        free_text(result + 4)
        return LibC::EAI_FAIL
      end
      items, count = Memory.pointer((result + 4).as(Int32*).value), (result + 8).as(Int32*).value
      # The size of an `ip-address`.
      addresses = Array(Address).new(count) { |i| Address.load_ip(items + 18 * i) }
      Memory.free(items, count)
      addresses
    end

    # What both kinds of sockets have.
    module Common
      include Base

      @reading = Signal.new
      @writing = Signal.new

      # Initializes a WASI 0.3 socket wrapper with handle *socket* and IPv6 flag *v6*.
      def initialize(@socket : Int32, @v6 : Bool)
      end

      # Makes all fibers continue that wait.
      def interrupt : Nil
        @interrupted = true
        @reading.notify
        @writing.notify
      end

      # Whether the host still does something with it that nobody waits for. It cannot be closed then.
      @abandoned = false

      # Awaits an async WASI 0.3 subtask, marking the socket abandoned on `WouldBlockError`.
      private def finish(status : Int32, signal : Signal, timeout : Time::Span?, *memory : UInt8*) : Bool
        Preview3.finish(status, signal, timeout, *memory)
      rescue error : WouldBlockError
        @abandoned = true
        raise error
      end

      # Executes a synchronous WASI 0.3 call yielding a result buffer and returns its `Errno`.
      private def complete(alignment : Int32 = 4, & : UInt8* ->) : Errno
        result = uninitialized UInt64[8]
        bytes = result.to_unsafe.as(UInt8*)
        yield bytes
        Preview3.error(bytes, alignment)
      end

      # Executes a WASI 0.3 call returning an `ip-socket-address` or `Errno`.
      private def address(& : UInt8* ->) : Address | Errno
        result = uninitialized UInt64[8]
        bytes = result.to_unsafe.as(UInt8*)
        yield bytes
        error = Preview3.error(bytes)
        return Address.load(bytes + 4) if error.none?
        # The socket is in another state than that, which is not what programs expect to read.
        error.einval? ? Errno::ENOTCONN : error
      end

      # Reads a number of `T` from a result.
      private def number(type : T.class, & : UInt8* ->) : UInt64 | Errno forall T
        result = uninitialized UInt64[8]
        bytes = result.to_unsafe.as(UInt8*)
        yield bytes
        alignment = Math.max(sizeof(T), 4)
        error = Preview3.error(bytes, alignment)
        error.none? ? (bytes + alignment).as(T*).value.to_u64 : error
      end
    end

    # :nodoc:
    # WASI 0.3 asynchronous TCP socket implementation backed by `wasi:sockets/types@0.3.0`.
    class TCP
      include Common

      # The stream of connections of a socket that listens.
      @connections = 0

      # Streams, and futures that say why these ended. They are there once they are used.
      @input = 0
      @input_result = 0
      @output = 0
      @output_result = 0
      @connected = false
      @input_closed = false
      @output_closed = false

      # Creates a new WASI 0.3 TCP socket for IPv6 (*v6* true) or IPv4.
      def self.create(v6 : Bool) : self | Errno
        result = Preview3.memory
        LibTCP.create(v6 ? 1 : 0, result)
        error = Preview3.error(result)
        error.none? ? new(result.as(Int32*)[1], v6) : error
      end

      # Binds the TCP socket to *address*.
      def bind(address : Address) : Errno
        error = complete { |result| LibTCP.bind(@socket, *address.flat, result) }
        @bound = error.none?
        error
      end

      # Starts listening for incoming TCP connections with hint *backlog*.
      def listen(backlog : Int32) : Errno
        unless @bound
          error = bind(Address.any(@v6))
          return error unless error.none?
        end
        # This is a hint, which hosts may not know what to do with.
        complete { |result| LibTCP.set_listen_backlog_size(@socket, Math.max(backlog, 1).to_i64, result) }
        complete do |result|
          LibTCP.listen(@socket, result)
          @connections = result.as(Int32*)[1] if result.value == 0
        end
      end

      # Waits for a stream or future that is read or written. Returns how many elements that were, and
      # whether it has ended. The number is nil if the time was over before.
      private def transfer(status : Int32, waitable : Int32, signal : Signal, timeout : Time::Span?, memory : UInt8*, & : -> Int32) : {Int32?, Bool}
        begin
          status = Task.wait_for(waitable, signal, timeout, memory) { yield } if status == Task::BLOCKED
        rescue error : WouldBlockError
          @abandoned = true
          raise error
        end
        count = (status.to_u32! >> Endpoint::COUNT).to_i32!
        reason = status & 0xf
        {count == 0 && reason == CANCELLED ? nil : count, reason == DROPPED}
      end

      # Stream/future completion reason indicating the peer dropped its end.
      private DROPPED = 1

      # Stream/future completion reason indicating the operation was cancelled.
      private CANCELLED = 2

      # Accepts an incoming TCP connection from the listen stream, waiting up to *timeout*.
      def accept(timeout : Time::Span?) : self | Errno | Nil
        return Errno::EINVAL if @connections == 0
        accepted = Preview3.memory
        stream = @connections
        until @interrupted
          count, ended = transfer(LibTCP.accept(stream, accepted, 1), stream, @reading, timeout, accepted) { LibTCP.cancel_accept(stream) }
          return if count.nil?
          return TCP.new(accepted.as(Int32*).value, @v6).tap(&.connected) unless count == 0
          return Errno::ECONNABORTED if ended
        end
        Errno::ECANCELED
      end

      # Marks this TCP socket as bound and connected.
      protected def connected : Nil
        @bound = @connected = true
      end

      # Asynchronously connects the TCP socket to *address*, waiting up to *timeout*.
      def connect(address : Address, timeout : Time::Span?) : Errno?
        memory = Preview3.memory
        memory.as(Int32*).value = @socket
        address.store(memory + 4)
        result = Preview3.memory
        unless finish(LibTCP.connect(memory, result), @writing, timeout, memory, result)
          return @interrupted ? Errno::ECANCELED : nil
        end
        error = Preview3.error(result)
        connected if error.none?
        error
      end

      # Reads why a stream has ended.
      private def result(future : Int32, signal : Signal) : Errno
        result = Preview3.memory
        count, _ = transfer(LibTCP.read_result(future, result), future, signal, nil, result) { LibTCP.cancel_result(future) }
        count.nil? ? Errno::NONE : Preview3.error(result)
      end

      # Reads bytes from the TCP receive stream into *slice*, waiting up to *timeout*.
      def read(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        return Errno::ENOTCONN unless @connected
        return 0 if @input_closed || @interrupted
        if @input == 0
          ends = uninitialized Int32[2]
          LibTCP.receive(@socket, ends)
          @input, @input_result = ends[0], ends[1]
        end
        stream = @input
        loop do
          count, ended = transfer(LibTCP.read(stream, slice, slice.size), stream, @reading, timeout, slice.to_unsafe) { LibTCP.cancel_read(stream) }
          @input_closed = true if ended
          return if count.nil?
          return count unless count == 0
          next unless ended
          error = result(@input_result, @reading)
          drop_input
          return error.none? ? 0 : error
        end
      end

      # Drops the TCP receive stream and its trailing result future.
      private def drop_input : Nil
        @input_closed = true
        return if @input == 0
        LibTCP.drop_read(@input)
        LibTCP.drop_result(@input_result)
        @input = 0
      end

      # Writes bytes from *slice* to the TCP send stream, waiting up to *timeout*.
      def write(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        return Errno::ENOTCONN unless @connected
        return Errno::EPIPE if @output_closed
        return 0 if slice.empty?
        if @output == 0
          ends = LibTCP.new_stream
          @output = (ends >> 32).to_i32!
          @output_result = LibTCP.send(@socket, ends.to_i32!)
        end
        stream = @output
        until @interrupted
          count, ended = transfer(LibTCP.write(stream, slice, slice.size), stream, @writing, timeout, slice.to_unsafe) { LibTCP.cancel_write(stream) }
          return if count.nil?
          return count unless count == 0
          next unless ended
          error = result(@output_result, @writing)
          drop_output
          return error.none? ? Errno::EPIPE : error
        end
        Errno::ECANCELED
      end

      # Drops the TCP send stream and its trailing result future.
      private def drop_output : Nil
        @output_closed = true
        return if @output == 0
        LibTCP.drop_write(@output)
        LibTCP.drop_result(@output_result)
        @output = 0
      end

      # Marks the read half closed and wakes any fiber waiting to read.
      def close_read : Errno
        return Errno::ENOTCONN unless @connected
        # Another fiber may be reading.
        @input_closed = true
        @reading.notify
        Errno::NONE
      end

      # Closes the write half by dropping the send stream.
      def close_write : Errno
        return Errno::ENOTCONN unless @connected
        if @output == 0 && !@output_closed
          # The other side only learns about it from a stream that ends.
          ends = LibTCP.new_stream
          @output = (ends >> 32).to_i32!
          @output_result = LibTCP.send(@socket, ends.to_i32!)
        end
        drop_output
        Errno::NONE
      end

      # Returns the local bound `Address` of the TCP socket.
      def local_address : Address | Errno
        address { |result| LibTCP.local_address(@socket, result) }
      end

      # Returns the remote peer `Address` of the TCP socket.
      def remote_address : Address | Errno
        address { |result| LibTCP.remote_address(@socket, result) }
      end

      # Queries the TCP socket *option*.
      def option(option : Option) : UInt64 | Errno
        case option
        in .keep_alive?           then number(UInt8) { |result| LibTCP.keep_alive_enabled(@socket, result) }
        in .keep_alive_idle_time? then number(UInt64) { |result| LibTCP.keep_alive_idle_time(@socket, result) }
        in .keep_alive_interval?  then number(UInt64) { |result| LibTCP.keep_alive_interval(@socket, result) }
        in .keep_alive_count?     then number(UInt32) { |result| LibTCP.keep_alive_count(@socket, result) }
        in .receive_buffer_size?  then number(UInt64) { |result| LibTCP.receive_buffer_size(@socket, result) }
        in .send_buffer_size?     then number(UInt64) { |result| LibTCP.send_buffer_size(@socket, result) }
        end
      end

      # Sets the TCP socket *option* to *value*.
      def set_option(option : Option, value : UInt64) : Errno
        number = value.to_i64!
        complete do |result|
          case option
          in .keep_alive?           then LibTCP.set_keep_alive_enabled(@socket, number.to_i32!, result)
          in .keep_alive_idle_time? then LibTCP.set_keep_alive_idle_time(@socket, number, result)
          in .keep_alive_interval?  then LibTCP.set_keep_alive_interval(@socket, number, result)
          in .keep_alive_count?     then LibTCP.set_keep_alive_count(@socket, number.to_i32!, result)
          in .receive_buffer_size?  then LibTCP.set_receive_buffer_size(@socket, number, result)
          in .send_buffer_size?     then LibTCP.set_send_buffer_size(@socket, number, result)
          end
        end
      end

      # Nothing uses it any more.
      def close : Nil
        return if @abandoned
        drop_input
        drop_output
        LibTCP.drop_accept(@connections) unless @connections == 0
        LibTCP.drop(@socket)
      end
    end

    # :nodoc:
    # WASI 0.3 asynchronous UDP socket implementation backed by `wasi:sockets/types@0.3.0`.
    class UDP
      include Common

      @connected = false

      # Creates a new WASI 0.3 UDP socket for IPv6 (*v6* true) or IPv4.
      def self.create(v6 : Bool) : self | Errno
        result = Preview3.memory
        LibUDP.create(v6 ? 1 : 0, result)
        error = Preview3.error(result)
        error.none? ? new(result.as(Int32*)[1], v6) : error
      end

      # Binds the UDP socket to *address*.
      def bind(address : Address) : Errno
        error = complete { |result| LibUDP.bind(@socket, *address.flat, result) }
        @bound = error.none?
        error
      end

      # Connects the UDP socket to default peer *address*.
      def connect(address : Address, timeout : Time::Span?) : Errno?
        error = complete { |result| LibUDP.connect(@socket, *address.flat, result) }
        @bound = @connected = true if error.none?
        error
      end

      # Asynchronously receives a UDP datagram into *slice*, waiting up to *timeout*.
      def receive(slice : Bytes, timeout : Time::Span?) : {Int32, Address} | Errno | Nil
        unless @bound
          error = bind(Address.any(@v6))
          return error unless error.none?
        end
        return Errno::ECANCELED if @interrupted
        result = Preview3.memory
        unless finish(LibUDP.receive(@socket, result), @reading, timeout, result)
          return @interrupted ? Errno::ECANCELED : nil
        end
        error = Preview3.error(result)
        return error unless error.none?
        bytes, size = Memory.pointer(result.as(Int32*)[1]), result.as(Int32*)[2]
        # What does not fit is lost.
        count = Math.min(size, slice.size)
        slice.copy_from(bytes, count)
        Memory.free(bytes, size)
        {count, Address.load(result + 12)}
      end

      # Asynchronously sends a UDP datagram containing *slice* to *address* (or the connected peer), waiting up to *timeout*.
      def send(slice : Bytes, address : Address?, timeout : Time::Span?) : Int32 | Errno | Nil
        return Errno::EDESTADDRREQ unless address || @connected
        return Errno::ECANCELED if @interrupted
        memory = Preview3.memory
        memory.as(Int32*).value = @socket
        Memory.write(slice, memory + 4)
        memory[12] = address ? 1_u8 : 0_u8
        address.try(&.store(memory + 16))
        result = Preview3.memory
        unless finish(LibUDP.send(memory, result), @writing, timeout, memory, slice.to_unsafe, result)
          return @interrupted ? Errno::ECANCELED : nil
        end
        error = Preview3.error(result)
        # The host has given it an address if it had none.
        @bound = true if error.none?
        error.none? ? slice.size : error
      end

      # Returns the local bound `Address` of the UDP socket.
      def local_address : Address | Errno
        address { |result| LibUDP.local_address(@socket, result) }
      end

      # Returns the connected peer `Address` of the UDP socket.
      def remote_address : Address | Errno
        address { |result| LibUDP.remote_address(@socket, result) }
      end

      # Queries the UDP socket *option*.
      def option(option : Option) : UInt64 | Errno
        case option
        when .receive_buffer_size? then number(UInt64) { |result| LibUDP.receive_buffer_size(@socket, result) }
        when .send_buffer_size?    then number(UInt64) { |result| LibUDP.send_buffer_size(@socket, result) }
        else                            Errno::ENOPROTOOPT
        end
      end

      # Sets the UDP socket *option* to *value*.
      def set_option(option : Option, value : UInt64) : Errno
        case option
        when .receive_buffer_size? then complete { |result| LibUDP.set_receive_buffer_size(@socket, value.to_i64!, result) }
        when .send_buffer_size?    then complete { |result| LibUDP.set_send_buffer_size(@socket, value.to_i64!, result) }
        else                            Errno::ENOPROTOOPT
        end
      end

      # Drops the UDP socket handle unless it was abandoned by an interrupted operation.
      def close : Nil
        return if @abandoned
        LibUDP.drop(@socket)
      end
    end
  end
end
