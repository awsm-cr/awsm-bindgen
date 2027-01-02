{% skip_file unless flag?(:wasm32) %}

# Crystal's sockets, which are not implemented for WebAssembly otherwise.

# :nodoc:
module Crystal::System::Socket
  # Returns the WASI socket backend registered for this socket's descriptor.
  private def awsm_socket
    Awsm::Bindings::Runtime::Sockets.get(fd)
  end

  # Raises `Socket::Error` for *message* unless *error* is `Errno::NONE`.
  private def awsm_check(message : String, error : Errno) : Nil
    raise ::Socket::Error.from_os_error(message, error) unless error.none?
  end

  # Binds the socket to *addr*, raising `Socket::BindError` on failure.
  private def system_bind(addr, addrstr)
    error = awsm_socket.bind(Awsm::Bindings::Runtime::Sockets::Address.from(addr))
    ::Socket::BindError.from_os_error("Could not bind to '#{addrstr}'", error) unless error.none?
  end

  # Places the socket into listening mode with *backlog*.
  private def system_listen(backlog)
    error = awsm_socket.listen(backlog.to_i32)
    ::Socket::Error.from_os_error("Listen failed", error) unless error.none?
  end

  # Shuts down the read half of the socket.
  private def system_close_read
    awsm_check("shutdown read", awsm_socket.close_read)
  end

  # Shuts down the write half of the socket.
  private def system_close_write
    awsm_check("shutdown write", awsm_socket.close_write)
  end

  # Converts a WASI *address* result into a `Socket::IPAddress`, raising `Socket::Error` on `Errno`.
  private def awsm_address(address : Awsm::Bindings::Runtime::Sockets::Address | Errno, message : String) : ::Socket::IPAddress
    raise ::Socket::Error.from_os_error(message, address) if address.is_a?(Errno)
    address.to_ip_address
  end

  # Returns the socket's local `Socket::IPAddress`.
  private def system_local_address
    awsm_address(awsm_socket.local_address, "getsockname")
  end

  # Returns the socket's remote peer `Socket::IPAddress`.
  private def system_remote_address
    awsm_address(awsm_socket.remote_address, "getpeername")
  end

  # Queries a WASI socket *option*, raising `Socket::Error` on failure.
  private def awsm_option(option : Awsm::Bindings::Runtime::Sockets::Option) : UInt64
    value = awsm_socket.option(option)
    raise ::Socket::Error.from_os_error("getsockopt", value) if value.is_a?(Errno)
    value
  end

  # Sets a WASI socket *option* to *value*, validating that *value* is non-negative.
  private def awsm_set_option(option : Awsm::Bindings::Runtime::Sockets::Option, value : Int) : Nil
    raise ::Socket::Error.from_os_error("setsockopt", Errno::EINVAL) if value < 0
    awsm_check("setsockopt", awsm_socket.set_option(option, value.to_u64))
  end

  # Returns the socket send buffer size in bytes.
  private def system_send_buffer_size : Int
    awsm_option(:send_buffer_size).to_i32
  end

  # Sets the socket send buffer size to *val* bytes.
  private def system_send_buffer_size=(val : Int)
    awsm_set_option(:send_buffer_size, val)
  end

  # Returns the socket receive buffer size in bytes.
  private def system_recv_buffer_size : Int
    awsm_option(:receive_buffer_size).to_i32
  end

  # Sets the socket receive buffer size to *val* bytes.
  private def system_recv_buffer_size=(val : Int)
    awsm_set_option(:receive_buffer_size, val)
  end

  # Returns whether TCP keepalive is enabled.
  private def system_keepalive? : Bool
    awsm_option(:keep_alive) != 0
  end

  # Enables or disables TCP keepalive.
  private def system_keepalive=(val : Bool)
    awsm_set_option(:keep_alive, val ? 1 : 0)
  end

  # Returns the TCP keepalive idle time in seconds.
  private def system_tcp_keepalive_idle
    (awsm_option(:keep_alive_idle_time) // 1_000_000_000).to_i32
  end

  # Sets the TCP keepalive idle time to *val* seconds.
  private def system_tcp_keepalive_idle=(val : Int)
    awsm_set_option(:keep_alive_idle_time, val.to_i64 * 1_000_000_000)
    val
  end

  # Returns the TCP keepalive probe interval in seconds.
  private def system_tcp_keepalive_interval
    (awsm_option(:keep_alive_interval) // 1_000_000_000).to_i32
  end

  # Sets the TCP keepalive probe interval to *val* seconds.
  private def system_tcp_keepalive_interval=(val : Int)
    awsm_set_option(:keep_alive_interval, val.to_i64 * 1_000_000_000)
    val
  end

  # Returns the maximum number of TCP keepalive probes.
  private def system_tcp_keepalive_count
    awsm_option(:keep_alive_count).to_i32
  end

  # Sets the maximum number of TCP keepalive probes to *val*.
  private def system_tcp_keepalive_count=(val : Int)
    awsm_set_option(:keep_alive_count, val)
    val
  end

  # The remaining options are not there in WASI. Those that it has a fixed value for can only
  # be set to that.
  private def awsm_fixed(value, fixed) : Nil
    awsm_check("setsockopt", Errno::ENOPROTOOPT) unless value == fixed
  end

  # Hosts set this for sockets that listen.
  private def system_reuse_address? : Bool
    true
  end

  # Accepts `SO_REUSEADDR` changes as a no-op under WASI.
  private def system_reuse_address=(val : Bool)
    val
  end

  # Returns false since WASI does not support `SO_REUSEPORT`.
  private def system_reuse_port? : Bool
    false
  end

  # Rejects enabling `SO_REUSEPORT` with `ENOPROTOOPT`.
  private def system_reuse_port=(val : Bool)
    awsm_fixed(val, false)
  end

  # Returns false since WASI does not support `SO_BROADCAST`.
  private def system_broadcast? : Bool
    false
  end

  # Rejects enabling `SO_BROADCAST` with `ENOPROTOOPT`.
  private def system_broadcast=(val : Bool)
    awsm_fixed(val, false)
  end

  # Returns nil since WASI does not support `SO_LINGER`.
  private def system_linger
    nil
  end

  # Rejects non-nil `SO_LINGER` values with `ENOPROTOOPT`.
  private def system_linger=(val)
    awsm_fixed(val, nil)
    val
  end

  # Queries a supported raw socket option and yields its value.
  private def system_getsockopt(optname, optval, level = LibC::SOL_SOCKET, &)
    yield system_getsockopt(optname, optval, level)
  end

  # Queries `TCP_NODELAY` or `IPV6_V6ONLY`, raising `ENOPROTOOPT` for unsupported options.
  private def system_getsockopt(optname, optval, level = LibC::SOL_SOCKET)
    case {level.to_i, optname}
    when {LibC::IPPROTO_TCP, LibC::TCP_NODELAY}  then @awsm_no_delay ? 1 : 0
    when {LibC::IPPROTO_IPV6, LibC::IPV6_V6ONLY} then 1
    else
      raise ::Socket::Error.from_os_error("getsockopt", Errno::ENOPROTOOPT)
    end
  end

  # Whether the program wants small packets to be sent at once. WASI leaves that to the
  # host.
  @awsm_no_delay = false

  # Sets `TCP_NODELAY` (stored locally) or validates `IPV6_V6ONLY`, raising `ENOPROTOOPT` otherwise.
  private def system_setsockopt(optname, optval, level = LibC::SOL_SOCKET)
    case {level.to_i, optname}
    when {LibC::IPPROTO_TCP, LibC::TCP_NODELAY}  then @awsm_no_delay = optval != 0
    when {LibC::IPPROTO_IPV6, LibC::IPV6_V6ONLY} then awsm_fixed(optval, 1)
    else
      raise ::Socket::Error.from_os_error("setsockopt", Errno::ENOPROTOOPT)
    end
  end

  # WASI does not know interfaces of the network, so there is none with this name. The
  # block gets the reason, which is the one of Linux.
  def self.network_interface_to_index(name : String, & : Errno ->) : Int
    yield Errno::ENODEV
    0_u32
  end

  # Yields `Errno::ENXIO` since WASI does not expose network interfaces by index.
  def self.network_interface_from_index(index : Int, & : Errno ->) : String
    yield Errno::ENXIO
    ""
  end

  # Fibers wait whatever this says.
  private def system_blocking?
    false
  end

  # No-op because WASI sockets are driven cooperatively by fibers.
  private def system_blocking=(value)
  end

  # Returns false because WASI sockets are non-blocking at the OS layer.
  def self.get_blocking(fd : Handle)
    false
  end

  # No-op because WASI sockets are always driven non-blockingly.
  def self.set_blocking(fd : Handle, value : Bool)
  end

  # Returns true since WASI descriptors are never inherited across exec.
  private def system_close_on_exec?
    true
  end

  # No-op returning *arg* since WASI has no exec.
  private def system_close_on_exec=(arg : Bool)
    arg
  end

  # Returns false since sockets are not terminals.
  private def system_tty?
    false
  end

  # The block would get errors, but there are none.
  def socket_close(&) : Nil
    socket_close
  end

  # Closes the socket descriptor and releases its WASI socket backend.
  def socket_close : Nil
    close_volatile_fd?.try { |number| Awsm::Bindings::Runtime::Sockets.close(number) }
  end
end

# :nodoc:
class Crystal::EventLoop::Wasi
  # Creates a new WASI socket for *family* and *type*, returning `{handle, blocking}`.
  def socket(family : ::Socket::Family, type : ::Socket::Type, protocol : ::Socket::Protocol, blocking : Bool?) : {::Socket::Handle, Bool}
    {Awsm::Bindings::Runtime::Sockets.create(family, type), false}
  end

  # Creates a connected pair of in-memory stream sockets.
  def socketpair(type : ::Socket::Type, protocol : ::Socket::Protocol) : Tuple({::Socket::Handle, ::Socket::Handle}, Bool)
    raise ::Socket::Error.from_os_error("Failed to create socket pair", Errno::EPROTONOSUPPORT) unless type.stream?
    sockets = Awsm::Bindings::Runtime::Sockets::Local.pair
    {sockets.map { |socket| Awsm::Bindings::Runtime::Sockets.add(socket) }, false}
  end

  # Unwraps an I/O byte count or raises `IO::TimeoutError` / `IO::Error` for nil or `Errno`.
  private def awsm_count(socket : ::Socket, operation : String, verb : String, result : Int32 | Errno | Nil) : Int32
    case result
    in Int32 then result
    in Nil   then raise IO::TimeoutError.new("#{verb} timed out")
    in Errno then raise IO::Error.from_os_error(operation, result, target: socket)
    end
  end

  # Something that was waited for did not happen because another fiber closed the socket.
  private def awsm_check_open(socket : ::Socket, state) : Nil
    raise IO::Error.new("Closed stream") if socket.closed? || state.interrupted?
  end

  # Reads from *socket* into *slice* using the WASI socket backend.
  def read(socket : ::Socket, slice : Bytes) : Int32
    return 0 if slice.empty?
    state = Awsm::Bindings::Runtime::Sockets.get(socket.fd)
    result = state.read(slice, socket.read_timeout)
    awsm_check_open(socket, state) unless result.is_a?(Int32) && result > 0
    awsm_count(socket, "read", "Read", result)
  end

  # Writes *slice* to *socket* using the WASI socket backend.
  def write(socket : ::Socket, slice : Bytes) : Int32
    state = Awsm::Bindings::Runtime::Sockets.get(socket.fd)
    result = state.write(slice, socket.write_timeout)
    awsm_check_open(socket, state) unless result.is_a?(Int32)
    awsm_count(socket, "write", "Write", result)
  end

  # Receives a datagram and sender address from *socket* into *slice*.
  def receive_from(socket : ::Socket, slice : Bytes) : Tuple(Int32, ::Socket::Address)
    state = Awsm::Bindings::Runtime::Sockets.get(socket.fd)
    received = state.receive(slice, socket.read_timeout)
    return {received[0], received[1].to_ip_address.as(::Socket::Address)} if received.is_a?(Tuple)
    awsm_check_open(socket, state)
    awsm_count(socket, "recvfrom", "Read", received)
    raise "unreachable"
  end

  # Sends a datagram in *slice* through *socket* to *address*.
  def send_to(socket : ::Socket, slice : Bytes, address : ::Socket::Address) : Int32
    state = Awsm::Bindings::Runtime::Sockets.get(socket.fd)
    result = state.send(slice, Awsm::Bindings::Runtime::Sockets::Address.from(address), socket.write_timeout)
    raise ::Socket::Error.from_os_error("Error sending datagram to #{address}", result) if result.is_a?(Errno)
    awsm_count(socket, "sendto", "Write", result)
  end

  # Connects *socket* to *address* with an optional *timeout*, returning an `IO::Error` on failure.
  def connect(socket : ::Socket, address : ::Socket::Addrinfo | ::Socket::Address, timeout : ::Time::Span | ::Nil) : IO::Error?
    state = Awsm::Bindings::Runtime::Sockets.get(socket.fd)
    error = state.connect(Awsm::Bindings::Runtime::Sockets::Address.from(address), timeout)
    return IO::TimeoutError.new("Connect timed out") unless error
    return if error.none?
    ::Socket::ConnectError.from_os_error("connect", error)
  end

  # Accepts an incoming connection on *socket*, returning `{handle, blocking}` or nil if closed.
  def accept(socket : ::Socket) : {::Socket::Handle, Bool}?
    return if socket.closed?
    state = Awsm::Bindings::Runtime::Sockets.get(socket.fd)
    result = state.accept(socket.read_timeout)
    # It does not matter why nothing comes any more.
    return if socket.closed? || state.interrupted?
    case result
    when Nil   then raise IO::TimeoutError.new("Accept timed out")
    when Errno then raise ::Socket::Error.from_os_error("accept", result)
    else            {Awsm::Bindings::Runtime::Sockets.add(result), false}
    end
  end

  # What is copied at once.
  private AWSM_CHUNK = 65536

  # Copies up to *count* bytes from file descriptor *fd* at *offset* to *socket*.
  def sendfile(socket : ::Socket, fd : System::FileDescriptor::Handle, offset : Int64, count : Int64, flags : Int32) : Int64
    buffer = Bytes.new(Math.min(count, AWSM_CHUNK))
    size = LibC.pread(fd, buffer, buffer.size, offset)
    raise IO::Error.from_errno("sendfile") if size == -1
    size == 0 ? 0_i64 : write(socket, buffer[0, size]).to_i64
  end

  # Interrupts any fibers currently waiting on *socket*.
  def shutdown(socket : ::Socket) : Nil
    Awsm::Bindings::Runtime::Sockets.get?(socket.fd).try(&.interrupt)
  end

  # Closes *socket* by delegating to `Socket#socket_close`.
  def close(socket : ::Socket) : Nil
    socket.socket_close
  end
end
