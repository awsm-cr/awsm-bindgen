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

      def bind(address : Address) : Errno
        Errno::EOPNOTSUPP
      end

      def listen(backlog : Int32) : Errno
        Errno::EOPNOTSUPP
      end

      def accept(timeout : Time::Span?) : self | Errno | Nil
        Errno::EOPNOTSUPP
      end

      def connect(address : Address, timeout : Time::Span?) : Errno?
        Errno::EOPNOTSUPP
      end

      def read(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        received = receive(slice, timeout)
        received.is_a?(Tuple) ? received[0] : received
      end

      def write(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        send(slice, nil, timeout)
      end

      def receive(slice : Bytes, timeout : Time::Span?) : {Int32, Address} | Errno | Nil
        Errno::EOPNOTSUPP
      end

      def send(slice : Bytes, address : Address?, timeout : Time::Span?) : Int32 | Errno | Nil
        Errno::EOPNOTSUPP
      end

      def close_read : Errno
        Errno::EOPNOTSUPP
      end

      def close_write : Errno
        Errno::EOPNOTSUPP
      end

      def local_address : Address | Errno
        Errno::EOPNOTSUPP
      end

      def remote_address : Address | Errno
        Errno::EOPNOTSUPP
      end

      def option(option : Option) : UInt64 | Errno
        Errno::ENOPROTOOPT
      end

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

      def self.pair : {self, self}
        there, back = Pipe.new, Pipe.new
        {new(there, back), new(back, there)}
      end

      def initialize(@input : Pipe, @output : Pipe)
      end

      def read(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        @input.read(slice, timeout)
      end

      def write(slice : Bytes, timeout : Time::Span?) : Int32 | Errno | Nil
        return 0 if slice.empty?
        count = @output.write(slice, timeout)
        count == 0 ? Errno::EPIPE : count
      end

      def close_read : Errno
        @input.close_read
        Errno::NONE
      end

      def close_write : Errno
        @output.close_write
        Errno::NONE
      end

      def interrupt : Nil
        @interrupted = true
        close
      end

      def close : Nil
        close_read
        close_write
      end
    end

    # Sockets by what `Socket#fd` returns.
    @@open : Hash(Int32, Backend::TCP | Backend::UDP | Local)?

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

    def self.add(socket) : Int32
      PipeEnd.next_number.tap { |number| open[number] = socket }
    end

    def self.get(number : Int32) : Backend::TCP | Backend::UDP | Local
      open[number]? || raise ::Socket::Error.from_os_error("No such socket", Errno::EBADF)
    end

    def self.get?(number : Int32) : Backend::TCP | Backend::UDP | Local | Nil
      open[number]?
    end

    def self.close(number : Int32) : Nil
      open.delete(number).try(&.close)
    end

    {% if Runtime.has_constant?(:ASYNCHRONOUS) %}
      alias Backend = Preview3
    {% else %}
      alias Backend = Preview2
    {% end %}
  end
end
