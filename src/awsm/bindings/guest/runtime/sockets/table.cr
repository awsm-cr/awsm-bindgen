{% skip_file unless flag?(:wasm32) %}

module Awsm::Bindings::Runtime
  # :nodoc:
  # What Crystal's sockets are in WebAssembly.
  #
  # There are two implementations. `Preview2` is for programs and for functions that are not
  # asynchronous, which wait by polling. `Preview3` is for worlds with asynchronous
  # functions, where waiting is up to the host. Each has a class `TCP` and a class `UDP`.
  #
  # Their methods return an error if the host reports one, and nil if the time to wait was
  # over before.
  module Sockets
    # What sockets of all kinds have. What is not here is not there for some of them.
    module Base
      # Whether the socket is being closed. What waits for it gets nothing then.
      getter? interrupted = false

      # Whether it has an address of its own.
      getter? bound = false

      # Binds the socket to *address*, defaulting to `Errno::EOPNOTSUPP`.
      def bind(address : Address) : Errno
        Errno::EOPNOTSUPP
      end

      # Starts listening with *backlog*, defaulting to `Errno::EOPNOTSUPP`.
      def listen(backlog : Int32) : Errno
        Errno::EOPNOTSUPP
      end

      # Accepts an incoming connection up to *timeout*, defaulting to `Errno::EOPNOTSUPP`.
      def accept(timeout : Time::Span?) : self | Errno | Nil
        Errno::EOPNOTSUPP
      end

      # Connects to *address* up to *timeout*, defaulting to `Errno::EOPNOTSUPP`.
      def connect(address : Address, timeout : Time::Span?) : Errno?
        Errno::EOPNOTSUPP
      end

      # Reads bytes into *slice* up to *timeout*, delegating to `#receive` by default.
      def read(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        received = receive(slice, timeout)
        received.is_a?(Tuple) ? received[0] : received
      end

      # Writes *slice* up to *timeout*, delegating to `#send` by default.
      def write(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        send(slice, nil, timeout)
      end

      # Receives a datagram into *slice* up to *timeout*, defaulting to `Errno::EOPNOTSUPP`.
      def receive(slice : Bytes, timeout : Time::Span?) : {Int32, Address} | Errno | Nil
        Errno::EOPNOTSUPP
      end

      # Sends *slice* to *address* up to *timeout*, defaulting to `Errno::EOPNOTSUPP`.
      def send(slice : Bytes, address : Address?, timeout : Time::Span?) : Int32 | Errno | Nil
        Errno::EOPNOTSUPP
      end

      # Shuts down reading on this socket, defaulting to `Errno::EOPNOTSUPP`.
      def close_read : Errno
        Errno::EOPNOTSUPP
      end

      # Shuts down writing on this socket, defaulting to `Errno::EOPNOTSUPP`.
      def close_write : Errno
        Errno::EOPNOTSUPP
      end

      # Returns the local bound `Address`, defaulting to `Errno::EOPNOTSUPP`.
      def local_address : Address | Errno
        Errno::EOPNOTSUPP
      end

      # Returns the remote peer `Address`, defaulting to `Errno::EOPNOTSUPP`.
      def remote_address : Address | Errno
        Errno::EOPNOTSUPP
      end

      # Queries socket *option*, defaulting to `Errno::ENOPROTOOPT`.
      def option(option : Option) : UInt64 | Errno
        Errno::ENOPROTOOPT
      end

      # Sets socket *option* to *value*, defaulting to `Errno::ENOPROTOOPT`.
      def set_option(option : Option, value : UInt64) : Errno
        Errno::ENOPROTOOPT
      end
    end

    # What WASI lets programs change. Times are in nanoseconds.
    enum Option
      KeepAlive
      KeepAliveIdleTime
      KeepAliveInterval
      KeepAliveCount
      ReceiveBufferSize
      SendBufferSize
    end

    # A socket of a pair in memory.
    class Local
      include Base

      # Creates a connected pair of bidirectional in-memory sockets backed by `Pipe`s.
      def self.pair : {self, self}
        there, back = Pipe.new, Pipe.new
        {new(there, back), new(back, there)}
      end

      # Initializes one end of a local socket pair with *input* and *output* pipes.
      def initialize(@input : Pipe, @output : Pipe)
      end

      # Reads bytes from the input pipe into *slice*, waiting up to *timeout*.
      def read(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        @input.read(slice, timeout)
      end

      # Writes *slice* to the output pipe, returning `Errno::EPIPE` if the peer closed reading.
      def write(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        return 0 if slice.empty?
        count = @output.write(slice, timeout)
        count == 0 ? Errno::EPIPE : count
      end

      # Closes the input pipe.
      def close_read : Errno
        @input.close_read
        Errno::NONE
      end

      # Closes the output pipe.
      def close_write : Errno
        @output.close_write
        Errno::NONE
      end

      # Marks this local socket interrupted and closes both ends.
      def interrupt : Nil
        @interrupted = true
        close
      end

      # Closes both the input and output pipes.
      def close : Nil
        close_read
        close_write
      end
    end

    # Sockets by what `Socket#fd` returns.
    @@open : Hash(Int32, Backend::TCP | Backend::UDP | Local)?

    # Lazily initializes and returns the table mapping synthetic descriptor numbers to sockets.
    private def self.open : Hash(Int32, Backend::TCP | Backend::UDP | Local)
      @@open ||= {} of Int32 => Backend::TCP | Backend::UDP | Local
    end

    # Returns the number of a new socket.
    def self.create(family : ::Socket::Family, type : ::Socket::Type) : Int32
      unless family.inet? || family.inet6?
        raise ::Socket::Error.from_os_error("Failed to create socket", Errno::EAFNOSUPPORT)
      end
      socket = case type
               when .stream? then Backend::TCP.create(family.inet6?)
               when .dgram?  then Backend::UDP.create(family.inet6?)
               else               Errno::EPROTONOSUPPORT
               end
      raise ::Socket::Error.from_os_error("Failed to create socket", socket) if socket.is_a?(Errno)
      add(socket)
    end

    # Registers *socket* in the open socket table and returns its synthetic descriptor number.
    def self.add(socket) : Int32
      PipeEnd.next_number.tap { |number| open[number] = socket }
    end

    # Looks up the socket for *number*, raising `EBADF` if it does not exist.
    def self.get(number : Int32) : Backend::TCP | Backend::UDP | Local
      open[number]? || raise ::Socket::Error.from_os_error("No such socket", Errno::EBADF)
    end

    # Looks up the socket for *number*, or returns nil if not found.
    def self.get?(number : Int32) : Backend::TCP | Backend::UDP | Local | Nil
      open[number]?
    end

    # Removes and closes the socket registered under *number*, if present.
    def self.close(number : Int32) : Nil
      open.delete(number).try(&.close)
    end

    {% if Runtime.has_constant?(:ASYNCHRONOUS) %}
      # Active WASI sockets backend (`Preview3` for asynchronous worlds).
      alias Backend = Preview3
    {% else %}
      # Active WASI sockets backend (`Preview2` for synchronous worlds and standalone programs).
      alias Backend = Preview2
    {% end %}
  end
end
