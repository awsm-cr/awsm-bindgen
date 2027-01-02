{% skip_file unless flag?(:wasm32) %}

lib LibC
  EAI_AGAIN    = -3
  EAI_FAIL     = -4
  EAI_NONAME   = -2
  EAI_SERVICE  = -8
  EAI_SOCKTYPE = -7
end

module Awsm::Bindings::Runtime::Sockets
  # :nodoc:
  # Finding out the addresses for a name.
  module Names
    # Services that programs are likely to know by name. There is no file with these.
    private SERVICES = {
      "domain" => 53, "ftp" => 21, "http" => 80, "https" => 443, "imap" => 143, "imaps" => 993, "ldap" => 389,
      "ntp" => 123, "pop3" => 110, "pop3s" => 995, "smtp" => 25, "ssh" => 22, "submission" => 587, "telnet" => 23,
    }

    # Yields all addresses that a name has. Raises if there are none.
    def self.resolve(domain : String, service, family : ::Socket::Family?, type : ::Socket::Type, protocol : ::Socket::Protocol, timeout : Time::Span?, & : ::Socket::IPAddress ->) : Nil
      found = false
      port = port(service)
      addresses(domain, timeout) do |addresses|
        case addresses
        when Nil
          raise IO::TimeoutError.new("DNS lookup timed out")
        when Int32
          fail(addresses, domain, service, type, protocol)
        end
        fail(LibC::EAI_SERVICE, domain, service, type, protocol) unless port
        addresses.each do |address|
          next unless family.nil? || family.unspec? || family.inet6? == address.v6?
          found = true
          yield address.to_ip_address(port)
        end
      end
      fail(LibC::EAI_NONAME, domain, service, type, protocol) unless found
    end

    # Raises `Socket::Addrinfo::Error` for WASI name resolution error code *error*.
    private def self.fail(error : Int32, domain : String, service, type : ::Socket::Type, protocol : ::Socket::Protocol) : NoReturn
      raise ::Socket::Addrinfo::Error.from_os_error(nil, Errno.new(error), domain: domain, type: type, protocol: protocol, service: service)
    end

    # Resolves *service* (port number or well-known service name) to a port integer, or nil if invalid.
    private def self.port(service) : Int32?
      case service
      when Nil then 0
      when Int then service.to_i if 0 <= service <= UInt16::MAX
      else          service.to_s.to_u16?.try(&.to_i32) || SERVICES[service.to_s]?
      end
    end

    # Yields what the host says, unless it is clear without it.
    private def self.addresses(domain : String, timeout : Time::Span?, & : Array(Address) | Int32 | Nil ->) : Nil
      if ::Socket::IPAddress.valid?(domain)
        yield [Address.from(::Socket::IPAddress.new(domain, 0))]
      elsif domain.downcase.rchop('.').in?("localhost", "ip6-localhost")
        # This never means anything else (RFC 6761), and the host may forbid looking up names.
        yield [Address.from(::Socket::IPAddress.new("::1", 0)), Address.from(::Socket::IPAddress.new("127.0.0.1", 0))]
      else
        yield Backend.resolve(domain, timeout)
      end
    end
  end
end

struct Socket::Addrinfo
  class Error
    # Returns human-readable messages for WASI `EAI_AGAIN` and `EAI_FAIL` error codes.
    def self.os_error_message(os_error : Errno | WinError, *, type, service, protocol, **opts)
      case os_error.value
      when LibC::EAI_AGAIN then "Temporary failure in name resolution"
      when LibC::EAI_FAIL  then "Non-recoverable failure in name resolution"
      else                      previous_def
      end
    end
  end
end

# :nodoc:
module Crystal::System::Addrinfo
  @awsm_address : ::Socket::IPAddress?

  # There are none of these.
  protected def initialize(addrinfo : Handle)
    @family, @type, @protocol, @size = ::Socket::Family::UNSPEC, ::Socket::Type::STREAM, ::Socket::Protocol::IP, 0
  end

  # :nodoc:
  # Creates an `Addrinfo` from a resolved *address*, socket *type*, and *protocol*.
  def initialize(address : ::Socket::IPAddress, @type : ::Socket::Type, @protocol : ::Socket::Protocol)
    @family = address.family
    @size = address.size
    @awsm_address = address
  end

  # Returns the resolved `Socket::IPAddress`.
  def system_ip_address : ::Socket::IPAddress
    @awsm_address.as(::Socket::IPAddress)
  end

  # Returns the underlying `LibC::Sockaddr*` pointer for the resolved IP address.
  def to_unsafe : LibC::Sockaddr*
    system_ip_address.to_unsafe
  end

  # Resolves *domain* and *service* via `Awsm::Bindings::Runtime::Sockets::Names.resolve` and yields each `Socket::Addrinfo`.
  def self.getaddrinfo(domain, service, family, type, protocol, timeout, flags = 0, & : ::Socket::Addrinfo ->)
    Awsm::Bindings::Runtime::Sockets::Names.resolve(domain, service, family, type, protocol, timeout) do |address|
      yield ::Socket::Addrinfo.new(address, type, protocol)
    end
  end
end
