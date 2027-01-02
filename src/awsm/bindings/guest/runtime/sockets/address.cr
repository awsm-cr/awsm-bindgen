{% skip_file unless flag?(:wasm32) %}

module Awsm::Bindings::Runtime::Sockets
  # :nodoc:
  # The address and port of a socket as WASI has it.
  struct Address
    # How much memory one needs.
    SIZE = 32

    # Returns the TCP or UDP port number.
    getter port : UInt16

    # The address in the order in which it is written: four bytes, or eight groups.
    getter parts : StaticArray(UInt16, 8)

    # Creates a WASI socket address with IPv6 flag *v6*, address *parts*, *port*, *flow*, and *scope*.
    def initialize(@v6 : Bool, @parts : StaticArray(UInt16, 8), @port : UInt16, @flow : UInt32 = 0_u32, @scope : UInt32 = 0_u32)
    end

    # Any address of this computer.
    def self.any(v6 : Bool) : self
      new(v6, StaticArray(UInt16, 8).new(0_u16), 0_u16)
    end

    # Converts a Crystal `Socket::Addrinfo` or `Socket::Address` into a WASI `Address`.
    def self.from(address : ::Socket::Addrinfo | ::Socket::Address) : self
      ip = address.is_a?(::Socket::Addrinfo) ? address.ip_address : address
      raise ::Socket::Error.new("Only IP addresses can be used in WebAssembly") unless ip.is_a?(::Socket::IPAddress)
      from(ip)
    end

    # Converts a Crystal `Socket::IPAddress` into a WASI `Address`.
    def self.from(address : ::Socket::IPAddress) : self
      parts = StaticArray(UInt16, 8).new(0_u16)
      if address.family.inet6?
        native = address.to_unsafe.as(LibC::SockaddrIn6*)
        bytes = pointerof(native.value.@sin6_addr).as(UInt8*)
        8.times { |i| parts[i] = bytes[2 * i].to_u16 << 8 | bytes[2 * i + 1] }
        new(true, parts, address.port.to_u16, swap(native.value.sin6_flowinfo), native.value.sin6_scope_id)
      else
        bytes = pointerof(address.to_unsafe.as(LibC::SockaddrIn*).value.@sin_addr).as(UInt8*)
        4.times { |i| parts[i] = bytes[i].to_u16 }
        new(false, parts, address.port.to_u16)
      end
    end

    # Converts *number* from network byte order (big-endian) to host byte order.
    private def self.swap(number : UInt32) : UInt32
      IO::ByteFormat::BigEndian.decode(UInt32, pointerof(number).as(UInt8*).to_slice(4))
    end

    # Converts this WASI address into a Crystal `Socket::IPAddress` using *port*.
    def to_ip_address(port : Int = @port) : ::Socket::IPAddress
      if @v6
        ::Socket::IPAddress.v6(@parts, port.to_u16, @scope.to_i32!)
      else
        ::Socket::IPAddress.v4(@parts[0], @parts[1], @parts[2], @parts[3], port: port)
      end
    end

    # Returns true if this is an IPv6 address.
    def v6? : Bool
      @v6
    end

    # As parameters of a core function.
    def flat : {Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32}
      port, flow, scope = @port.to_i32, @flow.to_i32!, @scope.to_i32!
      a, b, c, d, e, f, g, h = {% begin %}{ {% for i in 0..7 %} @parts[{{ i }}].to_i32, {% end %} }{% end %}
      @v6 ? {1, port, flow, a, b, c, d, e, f, g, h, scope} : {0, port, a, b, c, d, 0, 0, 0, 0, 0, 0}
    end

    # Reads an `ip-socket-address`.
    def self.load(from : UInt8*) : self
      port = (from + 4).as(UInt16*).value
      if from.value == 0
        new(false, load_parts(from + 6, false), port)
      else
        new(true, load_parts(from + 12, true), port, (from + 8).as(UInt32*).value, (from + 28).as(UInt32*).value)
      end
    end

    # Writes this address in WASI `ip-socket-address` canonical ABI layout at *to*.
    def store(to : UInt8*) : Nil
      to.value = @v6 ? 1_u8 : 0_u8
      (to + 4).as(UInt16*).value = @port
      if @v6
        (to + 8).as(UInt32*).value = @flow
        8.times { |i| (to + 12).as(UInt16*)[i] = @parts[i] }
        (to + 28).as(UInt32*).value = @scope
      else
        4.times { |i| to[6 + i] = @parts[i].to_u8! }
      end
    end

    # Reads an `ip-address`, which has no port.
    def self.load_ip(from : UInt8*) : self
      v6 = from.value != 0
      new(v6, load_parts(from + 2, v6), 0_u16)
    end

    # Loads IPv4 or IPv6 address segments from canonical ABI memory at *from*.
    private def self.load_parts(from : UInt8*, v6 : Bool) : StaticArray(UInt16, 8)
      parts = StaticArray(UInt16, 8).new(0_u16)
      if v6
        8.times { |i| parts[i] = from.as(UInt16*)[i] }
      else
        4.times { |i| parts[i] = from[i].to_u16 }
      end
      parts
    end
  end
end
