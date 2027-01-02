{% skip_file unless flag?(:wasm32) %}

require "./preview2_library"

module Awsm::Bindings::Runtime::Sockets
  # :nodoc:
  # Sockets of WASI 0.2. None of its functions waits. What to wait for are pollables, and
  # when no fiber can run, the host waits for all of them at once.
  module Preview2
    # What the host stores results in.
    alias Result = StaticArray(UInt64, 5)

    # An `error-code` of `wasi:sockets/network`.
    private ERRORS = [
      Errno::EIO, Errno::EACCES, Errno::EOPNOTSUPP, Errno::EINVAL, Errno::ENOMEM, Errno::ETIMEDOUT, Errno::EALREADY,
      Errno::EINVAL, Errno::EAGAIN, Errno::EINVAL, Errno::EMFILE, Errno::EADDRNOTAVAIL, Errno::EADDRINUSE,
      Errno::EHOSTUNREACH, Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ECONNABORTED, Errno::EMSGSIZE,
    ]

    # Its last ones are those of names.
    private NAME_ERRORS = [LibC::EAI_NONAME, LibC::EAI_AGAIN, LibC::EAI_FAIL]

    # Returns nil if a call was successful, or where the error is, which `alignment` of the
    # result decides.
    @[AlwaysInline]
    def self.failure(result : Pointer(Result), alignment : Int32) : UInt8*?
      bytes = result.as(UInt8*)
      bytes + alignment unless bytes.value == 0
    end

    # Translates a WASI `error-code` pointer *failure* into an `Errno` (or `Errno::NONE` if nil).
    def self.error(failure : UInt8*?) : Errno
      return Errno::NONE unless failure
      ERRORS[failure.value]? || Errno::EIO
    end

    # The network that programs may use. There is only one.
    class_getter network : Int32 { Network.instance_network }

    # What fibers wait for.
    @@pollables = [] of Int32
    @@signals = [] of Signal

    # Waits until something is ready. Returns false if `timeout` was over before.
    def self.wait(pollable : Int32, signal : Signal, timeout : Time::Span?) : Bool
      Events.source ||= ->(time : Time::Span?) { poll(time) }
      @@pollables << pollable
      @@signals << signal
      begin
        signal.wait(timeout)
      ensure
        if index = @@signals.index(signal)
          @@pollables.delete_at(index)
          @@signals.delete_at(index)
        end
      end
    end

    # Lets fibers continue whose pollables are ready, and waits until there are some or
    # the time is over. Returns false if there are no pollables.
    def self.poll(timeout : Time::Span?) : Bool
      return false if @@pollables.empty?
      # Nothing is ready faster by asking for it, so it only waits for a time if there is one.
      timer = Clock.subscribe(Math.max(timeout.total_nanoseconds.to_i64, 0_i64)) if timeout
      count = @@pollables.size
      @@pollables << timer if timer
      ready = uninitialized Int32[2]
      Poll.poll(@@pollables, @@pollables.size, ready)
      if timer
        @@pollables.pop
        Poll.drop(timer)
      end
      indexes = Memory.pointer(ready[0]).as(UInt32*)
      ready[1].times { |i| @@signals[indexes[i]].notify if indexes[i] < count }
      Memory.free(indexes.as(UInt8*), ready[1])
      true
    end

    # Addresses for a name, or an error.
    def self.resolve(name : String, timeout : Time::Span?) : Array(Address) | Int32 | Nil
      result = uninitialized Result
      Lookup.resolve(network, name, name.bytesize, pointerof(result).as(UInt8*))
      if failure = failure(pointerof(result), 4)
        return name_error(failure)
      end
      stream = (pointerof(result).as(Int32*) + 1).value
      pollable = Lookup.subscribe(stream)
      begin
        addresses(stream, pollable, timeout)
      ensure
        Poll.drop(pollable)
        Lookup.drop(stream)
      end
    end

    # Reads all IP addresses from a WASI 0.2 `resolve-address-stream` *stream* until completion or *timeout*.
    private def self.addresses(stream : Int32, pollable : Int32, timeout : Time::Span?) : Array(Address) | Int32 | Nil
      addresses = [] of Address
      signal = Signal.new
      loop do
        result = uninitialized Result
        bytes = pointerof(result).as(UInt8*)
        Lookup.next(stream, bytes)
        if failure = failure(pointerof(result), 2)
          return name_error(failure) unless error(failure).eagain?
          return unless wait(pollable, signal, timeout)
        elsif bytes[2] == 0
          return addresses
        else
          addresses << Address.load_ip(bytes + 4)
        end
      end
    end

    # Maps a WASI name-lookup error byte at *failure* to an `Errno` or `LibC::EAI_*` code.
    private def self.name_error(failure : UInt8*) : Int32
      code = failure.value.to_i32
      code < ERRORS.size ? ERRORS[code].value.to_i32 : NAME_ERRORS[code - ERRORS.size]? || LibC::EAI_FAIL
    end

    # What both kinds of sockets have.
    module Common
      include Base

      @reading = Signal.new
      @writing = Signal.new

      # Pollables, which are made when they are needed.
      @socket_ready = 0
      @input_ready = 0
      @output_ready = 0

      # Initializes a WASI 0.2 socket wrapper with handle *socket* and IPv6 flag *v6*.
      def initialize(@socket : Int32, @v6 : Bool)
      end

      # Makes all fibers continue that wait.
      def interrupt : Nil
        @interrupted = true
        @reading.notify
        @writing.notify
      end

      # Repeats a call until it is complete. Returns nil if `timeout` was over before.
      private def finish(alignment : Int32, timeout : Time::Span? = nil, & : UInt8* ->) : Errno?
        result = uninitialized Result
        loop do
          yield pointerof(result).as(UInt8*)
          error = Preview2.error(Preview2.failure(pointerof(result), alignment))
          return error unless error.eagain?
          return unless Preview2.wait(socket_ready, @writing, timeout)
          return Errno::ECANCELED if @interrupted
        end
      end

      # Executes a single-step WASI call yielding a result buffer and returns its `Errno`.
      private def complete(& : UInt8* ->) : Errno
        result = uninitialized Result
        yield pointerof(result).as(UInt8*)
        Preview2.error(Preview2.failure(pointerof(result), 1))
      end

      # Executes a WASI call returning an `ip-socket-address` or `Errno`.
      private def address(& : UInt8* ->) : Address | Errno
        result = uninitialized Result
        bytes = pointerof(result).as(UInt8*)
        yield bytes
        failure = Preview2.failure(pointerof(result), 4)
        return Address.load(bytes + 4) unless failure
        error = Preview2.error(failure)
        # The socket is in another state than that, which is not what programs expect to read.
        error.einval? ? Errno::ENOTCONN : error
      end

      # Reads a number of `T` from a result.
      private def number(type : T.class, & : UInt8* ->) : UInt64 | Errno forall T
        result = uninitialized Result
        bytes = pointerof(result).as(UInt8*)
        yield bytes
        failure = Preview2.failure(pointerof(result), sizeof(T))
        failure ? Preview2.error(failure) : (bytes + sizeof(T)).as(T*).value.to_u64
      end

      # Drops *pollable* if non-zero.
      private def drop(pollable : Int32) : Nil
        Poll.drop(pollable) unless pollable == 0
      end
    end

    # :nodoc:
    # WASI 0.2 TCP socket implementation backed by `wasi:sockets/tcp` and `wasi:io/streams`.
    class TCP
      include Common

      @input = 0
      @output = 0

      # Creates a new WASI 0.2 TCP socket for IPv6 (*v6* true) or IPv4.
      def self.create(v6 : Bool) : self | Errno
        result = uninitialized Result
        CreateTCP.create(v6 ? 1 : 0, pointerof(result).as(UInt8*))
        failure = Preview2.failure(pointerof(result), 4)
        failure ? Preview2.error(failure) : new(pointerof(result).as(Int32*)[1], v6)
      end

      # Lazily subscribes to and returns the socket's readiness pollable.
      private def socket_ready : Int32
        @socket_ready = LibTCP.subscribe(@socket) if @socket_ready == 0
        @socket_ready
      end

      # Binds the TCP socket to *address*.
      def bind(address : Address) : Errno
        error = complete { |result| LibTCP.start_bind(@socket, Preview2.network, *address.flat, result) }
        return error unless error.none?
        error = finish(1) { |result| LibTCP.finish_bind(@socket, result) } || Errno::NONE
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
        error = complete { |result| LibTCP.start_listen(@socket, result) }
        return error unless error.none?
        finish(1) { |result| LibTCP.finish_listen(@socket, result) } || Errno::NONE
      end

      # Accepts an incoming TCP connection, waiting up to *timeout*.
      def accept(timeout : Time::Span?) : self | Errno | Nil
        result = uninitialized Result
        numbers = pointerof(result).as(Int32*)
        loop do
          return Errno::ECANCELED if @interrupted
          LibTCP.accept(@socket, pointerof(result).as(UInt8*))
          break unless failure = Preview2.failure(pointerof(result), 4)
          error = Preview2.error(failure)
          return error unless error.eagain?
          return unless Preview2.wait(socket_ready, @reading, timeout)
        end
        TCP.new(numbers[1], @v6).tap(&.connected(numbers[2], numbers[3]))
      end

      # Records the connected *input* and *output* stream handles and marks the socket bound.
      protected def connected(@input : Int32, @output : Int32) : Nil
        @bound = true
      end

      # Connects the TCP socket to *address*, waiting up to *timeout*.
      def connect(address : Address, timeout : Time::Span?) : Errno?
        error = complete { |result| LibTCP.start_connect(@socket, Preview2.network, *address.flat, result) }
        return error unless error.none?
        input = output = 0
        error = finish(4, timeout) do |result|
          LibTCP.finish_connect(@socket, result)
          input, output = result.as(Int32*)[1], result.as(Int32*)[2]
        end
        connected(input, output) if error.try(&.none?)
        error
      end

      # Says what went wrong with a stream, or returns nil if it was only closed.
      private def stream_error(failure : UInt8*) : Errno?
        return unless failure.value == 0
        error = (failure + 4).as(Int32*).value
        text = uninitialized Int32[2]
        Failure.debug_string(error, text)
        Failure.drop(error)
        # There is nothing else that says what it is.
        case Memory.string(text[0], text[1]).downcase
        when .includes?("timed"), .includes?("timeout") then Errno::ETIMEDOUT
        when .includes?("pipe")                         then Errno::EPIPE
        when .includes?("abort")                        then Errno::ECONNABORTED
        else                                                 Errno::ECONNRESET
        end
      end

      # Reads bytes from the TCP input stream into *slice*, waiting up to *timeout*.
      def read(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        return Errno::ENOTCONN if @input == 0
        result = uninitialized Result
        numbers = pointerof(result).as(Int32*)
        loop do
          return 0 if @interrupted
          Streams.read(@input, slice.size.to_i64, pointerof(result).as(UInt8*))
          if failure = Preview2.failure(pointerof(result), 4)
            return stream_error(failure) || 0
          end
          size = numbers[2]
          unless size == 0
            bytes = Memory.pointer(numbers[1])
            slice.copy_from(bytes, size)
            Memory.free(bytes)
            return size
          end
          @input_ready = Streams.subscribe_input(@input) if @input_ready == 0
          return unless Preview2.wait(@input_ready, @reading, timeout)
        end
      end

      # How much the host takes.
      @permitted = 0_u64

      # Whether the host may not have sent everything yet that it took.
      @unsent = false

      # Writes bytes from *slice* to the TCP output stream and flushes, waiting up to *timeout*.
      def write(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        return Errno::ENOTCONN if @output == 0
        return 0 if slice.empty?
        ready = permit(timeout)
        return ready unless ready.is_a?(Int32)
        size = Math.min(slice.size.to_u64, @permitted).to_i32
        result = uninitialized Result
        bytes = pointerof(result).as(UInt8*)
        Streams.write(@output, slice.to_unsafe, size, bytes)
        unless failure = Preview2.failure(pointerof(result), 4)
          Streams.flush(@output, bytes)
          failure = Preview2.failure(pointerof(result), 4)
        end
        return stream_error(failure) || Errno::EPIPE if failure
        # Other systems have taken what was written when this returns, so that it is sent even if
        # the socket is closed or the program ends. Here, that is so once more is permitted. If that
        # takes too long, it is the next call that fails.
        @permitted = 0_u64
        @unsent = true
        ready = permit(timeout)
        ready.is_a?(Errno) && !ready.ecanceled? ? ready : size
      end

      # Waits until the host takes something.
      private def permit(timeout : Time::Span?, closing : Bool = false) : Int32 | Errno | Nil
        result = uninitialized Result
        while @permitted == 0
          return Errno::ECANCELED if @interrupted && !closing
          Streams.check_write(@output, pointerof(result).as(UInt8*))
          if failure = Preview2.failure(pointerof(result), 8)
            return stream_error(failure) || Errno::EPIPE
          end
          break unless (@permitted = result[1]) == 0
          @output_ready = Streams.subscribe_output(@output) if @output_ready == 0
          return unless Preview2.wait(@output_ready, @writing, timeout)
        end
        @unsent = false
        0
      end

      # Shuts down the read half of the TCP socket.
      def close_read : Errno
        shutdown(0)
      end

      # Shuts down the write half of the TCP socket.
      def close_write : Errno
        shutdown(1)
      end

      # Calls `wasi:sockets/tcp` shutdown with direction *how*.
      private def shutdown(how : Int32) : Errno
        error = complete { |result| LibTCP.shutdown(@socket, how, result) }
        error.einval? ? Errno::ENOTCONN : error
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
        return release unless @unsent
        # The host may not let anything else happen until that is sent.
        Fiber.new("closed socket") do
          permit(nil, closing: true)
          release
        end.enqueue
      end

      # What belongs to something else has to go first.
      private def release : Nil
        drop(@socket_ready)
        drop(@input_ready)
        drop(@output_ready)
        Streams.drop_input(@input) unless @input == 0
        Streams.drop_output(@output) unless @output == 0
        LibTCP.drop(@socket)
      end
    end

    # :nodoc:
    # WASI 0.2 UDP socket implementation backed by `wasi:sockets/udp`.
    class UDP
      include Common

      # Datagrams are only sent and received once these are there. They come with whom the socket
      # is connected to.
      @incoming = 0
      @outgoing = 0

      # Creates a new WASI 0.2 UDP socket for IPv6 (*v6* true) or IPv4.
      def self.create(v6 : Bool) : self | Errno
        result = uninitialized Result
        CreateUDP.create(v6 ? 1 : 0, pointerof(result).as(UInt8*))
        failure = Preview2.failure(pointerof(result), 4)
        failure ? Preview2.error(failure) : new(pointerof(result).as(Int32*)[1], v6)
      end

      # Lazily subscribes to and returns the socket's readiness pollable.
      private def socket_ready : Int32
        @socket_ready = LibUDP.subscribe(@socket) if @socket_ready == 0
        @socket_ready
      end

      # Binds the UDP socket to *address*.
      def bind(address : Address) : Errno
        error = complete { |result| LibUDP.start_bind(@socket, Preview2.network, *address.flat, result) }
        return error unless error.none?
        error = finish(1) { |result| LibUDP.finish_bind(@socket, result) } || Errno::NONE
        @bound = error.none?
        error
      end

      # Connects the UDP socket to default peer *address*.
      def connect(address : Address, timeout : Time::Span?) : Errno?
        open(address)
      end

      # Makes the streams.
      private def open(remote : Address?) : Errno
        unless @bound
          error = bind(Address.any(@v6))
          return error unless error.none?
        end
        drop_streams
        result = uninitialized Result
        LibUDP.stream(@socket, remote ? 1 : 0, *(remote || Address.any(false)).flat, pointerof(result).as(UInt8*))
        if failure = Preview2.failure(pointerof(result), 4)
          return Preview2.error(failure)
        end
        numbers = pointerof(result).as(Int32*)
        @incoming, @outgoing = numbers[1], numbers[2]
        Errno::NONE
      end

      # Drops active incoming and outgoing datagram streams and their pollables.
      private def drop_streams : Nil
        return if @incoming == 0
        drop(@input_ready)
        drop(@output_ready)
        @input_ready = @output_ready = 0
        LibUDP.drop_incoming(@incoming)
        LibUDP.drop_outgoing(@outgoing)
        @incoming = @outgoing = 0
      end

      # Receives a UDP datagram into *slice*, returning `{bytes_read, sender_address}` or an error/nil on timeout.
      def receive(slice : Bytes, timeout : Time::Span?) : {Int32, Address} | Errno | Nil
        if @incoming == 0
          error = open(nil)
          return error unless error.none?
        end
        result = uninitialized Result
        numbers = pointerof(result).as(Int32*)
        loop do
          return Errno::ECANCELED if @interrupted
          LibUDP.receive(@incoming, 1_i64, pointerof(result).as(UInt8*))
          if failure = Preview2.failure(pointerof(result), 4)
            return Preview2.error(failure)
          end
          break unless numbers[2] == 0
          @input_ready = LibUDP.subscribe_incoming(@incoming) if @input_ready == 0
          return unless Preview2.wait(@input_ready, @reading, timeout)
        end
        datagram = Memory.pointer(numbers[1])
        address = Address.load(datagram + 8)
        bytes, size = Memory.pointer(datagram.as(Int32*)[0]), datagram.as(Int32*)[1]
        # What does not fit is lost.
        count = Math.min(size, slice.size)
        slice.copy_from(bytes, count)
        Memory.free(bytes, size)
        Memory.free(datagram)
        {count, address}
      end

      # Sends a UDP datagram containing *slice* to *address* (or the connected peer), waiting up to *timeout*.
      def send(slice : Bytes, address : Address?, timeout : Time::Span?) : Int32 | Errno | Nil
        if @outgoing == 0
          return Errno::EDESTADDRREQ unless address
          error = open(nil)
          return error unless error.none?
        end
        datagram = uninitialized UInt32[11]
        bytes = datagram.to_unsafe.as(UInt8*)
        Memory.write(slice, bytes)
        bytes[8] = address ? 1_u8 : 0_u8
        address.try(&.store(bytes + 12))
        loop do
          return Errno::ECANCELED if @interrupted
          permitted = number(UInt64) { |result| LibUDP.check_send(@outgoing, result) }
          return permitted if permitted.is_a?(Errno)
          unless permitted == 0
            sent = number(UInt64) { |result| LibUDP.send(@outgoing, bytes, 1, result) }
            return sent if sent.is_a?(Errno)
            return slice.size unless sent == 0
          end
          @output_ready = LibUDP.subscribe_outgoing(@outgoing) if @output_ready == 0
          return unless Preview2.wait(@output_ready, @writing, timeout)
        end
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

      # Drops the UDP socket, its datagram streams, and its readiness pollable.
      def close : Nil
        drop(@socket_ready)
        drop_streams
        LibUDP.drop(@socket)
      end
    end
  end
end
