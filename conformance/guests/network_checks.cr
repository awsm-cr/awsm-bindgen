# What sockets and pipes have to do. `sockets.cr` runs this as a program and `network.cr` in an
# asynchronous function. Crystal programs for other systems have to pass, too: `network.cr`
# also compiles `sockets.cr` for the host.
require "http/client"
require "http/server"
require "socket"

module NetworkChecks
  extend self

  LOOPBACK = "127.0.0.1"

  # Names of what went wrong, and how many checks there were.
  class_getter failures = [] of String
  class_getter count = 0

  def check(name : String, value, expected) : Nil
    @@count += 1
    @@failures << "#{name}: #{value.inspect} instead of #{expected.inspect}" unless value == expected
  end

  # What the block raises.
  def failure(&) : String
    yield
    "nothing"
  rescue error
    "#{error.class}: #{error.message.to_s.lines.first?}"
  end

  # Runs the block in another fiber, and returns what that returns.
  def background(&block : -> String) : Channel(String)
    result = Channel(String).new(1)
    spawn do
      result.send(block.call)
    rescue error
      result.send("#{error.class}: #{error.message}")
    end
    result
  end

  def bytes(size : Int32) : Bytes
    Bytes.new(size) { |i| (i &* 7 &+ i // 256).to_u8! }
  end

  # Runs what the arguments say, and returns a report: nothing for all that needs no other program, the
  # ports of servers to use them, too, or `forbidden` if nothing is allowed.
  def run(arguments : Array(String)) : Array(String)
    return forbidden if arguments == ["forbidden"]
    @@failures.clear
    @@count = 0
    alone
    others(arguments[0].to_i, arguments[1].to_i, arguments[2].to_i) if arguments.size == 3
    @@failures.dup << "#{@@count} checks, #{@@failures.size} failures"
  end

  # Runs everything that needs no other program.
  def alone : Nil
    pipes
    tcp
    closing
    waiting
    addresses
    udp
    options
    http
    local
  end

  def pipes : Nil
    IO.pipe do |reader, writer|
      writer.puts "one"
      writer.puts "two"
      check "pipe: lines", {reader.gets, reader.gets}, {"one", "two"}
    end
    reader, writer = IO.pipe
    data = bytes(1_000_000)
    spawn do
      writer.write(data)
      writer.close
    end
    check "pipe: more than it holds", reader.getb_to_end == data, true
    check "pipe: end", reader.read_byte, nil
    reader.close
    reader, writer = IO.pipe
    reader.close
    check "pipe: nobody reads", failure { writer.write(data) }.ends_with?("Broken pipe"), true
    writer.close
    check "pipe: closed", failure { writer.write(data) }, "IO::Error: Closed stream"
    reader, writer = IO.pipe
    result = background { failure { reader.read_byte } }
    Fiber.yield
    reader.close
    check "pipe: closed while reading", result.receive, "IO::Error: Closed stream"
    result = background { failure { writer.write(data) } }
    check "pipe: nobody reads any more", result.receive.ends_with?("Broken pipe"), true
    reader, writer = IO.pipe
    result = background { failure { loop { writer.write(data) } } }
    Fiber.yield
    writer.close
    check "pipe: closed while writing", result.receive, "IO::Error: Closed stream"
    reader, writer = IO.pipe
    reader.read_timeout = writer.write_timeout = 10.milliseconds
    check "pipe: nothing to read", failure { reader.read_byte }, "IO::TimeoutError: Read timed out"
    check "pipe: no space", failure { writer.write(data) }, "IO::TimeoutError: Write timed out"
  end

  private def echo(client : TCPSocket) : Nil
    IO.copy(client, client)
    client.close_write
  rescue IO::Error
  ensure
    client.close
  end

  def tcp : Nil
    server = TCPServer.new(LOOPBACK, 0)
    address = server.local_address
    check "tcp: address", {address.address, address.port > 0}, {LOOPBACK, true}
    accepted = 0
    done = background do
      while client = server.accept?
        accepted += 1
        spawn echo(client)
      end
      "done"
    end
    results = Array.new(5) do |i|
      background do
        TCPSocket.open("localhost", address.port) do |socket|
          3.times { |line| socket.puts "#{i} #{line}" }
          socket.close_write
          socket.gets_to_end
        end
      end
    end
    check "tcp: several at once", results.map(&.receive), Array.new(5) { |i| "#{i} 0\n#{i} 1\n#{i} 2\n" }

    socket = TCPSocket.new(LOOPBACK, address.port)
    check "tcp: other side", {socket.remote_address.address, socket.remote_address.port}, {LOOPBACK, address.port}
    check "tcp: this side", socket.local_address.port.in?(0, address.port), false
    data = bytes(4_000_000)
    spawn do
      socket.write(data)
      socket.close_write
    end
    check "tcp: much", socket.getb_to_end == data, true
    check "tcp: end", {socket.read_byte, socket.gets}, {nil, nil}
    socket.close

    socket = TCPSocket.new(LOOPBACK, address.port)
    socket.sync = false
    socket << "buffered"
    socket.flush
    check "tcp: buffered", socket.read_string(8), "buffered"
    socket.close
    server.close
    check "tcp: server is closed", done.receive, "done"
    check "tcp: accepted", accepted, 7
    check "tcp: refused", failure { TCPSocket.new(LOOPBACK, address.port) }, "Socket::ConnectError: Error connecting to '#{LOOPBACK}:#{address.port}': Connection refused"
  end

  def closing : Nil
    server = TCPServer.new(LOOPBACK, 0)
    port = server.local_address.port
    check "bind: in use", failure { TCPServer.new(LOOPBACK, port) }.starts_with?("Socket::BindError: Could not bind to '#{LOOPBACK}:#{port}': Address "), true
    client = TCPSocket.new(LOOPBACK, port)
    peer = server.accept
    result = background { failure { client.read_byte } }
    sleep 5.milliseconds
    client.close
    check "close: while reading", result.receive, "IO::Error: Closed stream"
    check "close: other side", peer.gets, nil
    # The first ones may still be sent before the answer is there.
    result = background { failure { 100.times { peer.write(Bytes.new(1000)); sleep 1.millisecond } } }
    check "close: nobody reads", result.receive.matches?(/\AIO::Error: .*(Broken pipe|Connection reset by peer)\z/), true
    peer.close
    check "close: twice", failure { peer.close }, "nothing"
    check "close: read", failure { peer.read_byte }, "IO::Error: Closed stream"
    result = background { failure { server.accept } }
    sleep 5.milliseconds
    server.close
    check "close: while accepting", result.receive, "Socket::Error: Closed stream"
  end

  def waiting : Nil
    server = TCPServer.new(LOOPBACK, 0)
    server.read_timeout = 10.milliseconds
    check "timeout: accept", failure { server.accept }, "IO::TimeoutError: Accept timed out"
    server.read_timeout = nil
    client = TCPSocket.new(LOOPBACK, server.local_address.port)
    peer = server.accept
    client.read_timeout = client.write_timeout = 10.milliseconds
    check "timeout: read", failure { client.read_byte }, "IO::TimeoutError: Read timed out"
    peer.puts "late"
    check "timeout: afterwards", client.gets, "late"
    check "timeout: write", failure { loop { client.write(Bytes.new(100_000)) } }, "IO::TimeoutError: Write timed out"
    # Others go on in the meantime.
    ticks = 0
    spawn { 5.times { sleep 2.milliseconds; ticks += 1 } }
    quiet = TCPSocket.new(LOOPBACK, server.local_address.port)
    result = background { quiet.gets.to_s }
    200.times { sleep 5.milliseconds if ticks < 5 }
    check "timeout: others", ticks, 5
    server.accept.puts "awake"
    check "timeout: none", result.receive, "awake"
    [client, peer, quiet, server].each(&.close)
  end

  def addresses : Nil
    found = Socket::Addrinfo.tcp("localhost", "http").map(&.ip_address.to_s)
    check "names: localhost", found.includes?("#{LOOPBACK}:80"), true
    check "names: address", Socket::Addrinfo.udp("::1", 53).map(&.ip_address.to_s), ["[::1]:53"]
    check "names: family", Socket::Addrinfo.tcp("localhost", 1, Socket::Family::INET).map(&.family).uniq!, [Socket::Family::INET]
    check "names: service", failure { Socket::Addrinfo.tcp(LOOPBACK, "no-such-service") }.starts_with?("Socket::Addrinfo::Error: Hostname lookup for #{LOOPBACK} failed"), true
    check "names: port", failure { Socket::Addrinfo.tcp(LOOPBACK, 65536) }.starts_with?("Socket::Addrinfo::Error: Hostname lookup for #{LOOPBACK} failed"), true
    begin
      server = TCPServer.new("::1", 0)
    rescue Socket::BindError
      # Some computers have no IPv6.
      return
    end
    client = TCPSocket.new("::1", server.local_address.port)
    peer = server.accept
    client.puts "six"
    check "IPv6", {peer.gets, peer.remote_address.address, peer.family}, {"six", "::1", Socket::Family::INET6}
    [client, peer, server].each(&.close)
  end

  def udp : Nil
    server = UDPSocket.new
    server.bind(LOOPBACK, 0)
    client = UDPSocket.new
    client.bind(LOOPBACK, 0)
    server.read_timeout = 10.milliseconds
    check "udp: timeout", failure { server.receive }, "IO::TimeoutError: Read timed out"
    server.read_timeout = 5.seconds
    check "udp: sent", client.send("question", to: server.local_address), 8
    message, sender = server.receive
    check "udp: received", {message, sender}, {"question", client.local_address}
    client.connect(LOOPBACK, server.local_address.port)
    client.send("again")
    check "udp: connected", server.receive[0], "again"
    server.send("a long answer", to: sender)
    buffer = Bytes.new(6)
    check "udp: cut", {client.receive(buffer)[0], String.new(buffer)}, {6, "a long"}
    server.send("", to: sender)
    check "udp: empty", client.receive[0], ""
    check "udp: too long", failure { client.send(Bytes.new(70_000)) }.starts_with?("IO::Error: "), true
    result = background { failure { server.receive } }
    sleep 5.milliseconds
    server.close
    check "udp: closed while receiving", result.receive, "IO::Error: Closed stream"
    client.close
    # It gets an address when it sends something.
    first, second = UDPSocket.new, UDPSocket.new
    second.bind(LOOPBACK, 0)
    first.send("hello", to: second.local_address)
    check "udp: without bind", second.receive[0], "hello"
    [first, second].each(&.close)
  end

  def options : Nil
    server = TCPServer.new(LOOPBACK, 0)
    client = TCPSocket.new(LOOPBACK, server.local_address.port)
    client.keepalive = true
    check "options: keepalive", client.keepalive?, true
    client.tcp_keepalive_idle = 77
    check "options: idle time", client.tcp_keepalive_idle, 77
    client.tcp_nodelay = true
    check "options: no delay", client.tcp_nodelay?, true
    client.recv_buffer_size = 100_000
    check "options: buffer", client.recv_buffer_size >= 100_000, true
    check "options: reuse", {server.reuse_address?, server.reuse_port?}, {true, false}
    check "options: linger", client.linger, nil
    client.close
    server.close
  end

  # Serves requests until the block returns.
  def serve(& : Int32 ->) : Nil
    server = HTTP::Server.new([HTTP::CompressHandler.new]) do |context|
      case context.request.path
      when "/slow"
        sleep 30.milliseconds
        context.response.print "slow"
      when "/upgrade"
        context.response.upgrade do |io|
          io.puts "upgraded #{io.gets}"
          io.flush
        end
      else
        body = context.request.body.try(&.gets_to_end)
        context.response.content_type = "text/plain"
        context.response.print "#{context.request.method} #{context.request.path} #{body}"
      end
    end
    address = server.bind_tcp(LOOPBACK, 0)
    done = background { server.listen; "done" }
    yield address.port
    server.close
    check "http: server ended", done.receive, "done"
  end

  def http : Nil
    serve do |port|
      url = "http://#{LOOPBACK}:#{port}"
      check "http: get", HTTP::Client.get("#{url}/path").body, "GET /path "
      check "http: post", HTTP::Client.post("#{url}/form", body: "a=b").body, "POST /form a=b"
      results = Array.new(4) { background { HTTP::Client.get("#{url}/slow").body } }
      check "http: several at once", results.map(&.receive), ["slow"] * 4
      client = HTTP::Client.new(LOOPBACK, port)
      check "http: same connection", Array.new(3) { |i| client.get("/#{i}").body }, ["GET /0 ", "GET /1 ", "GET /2 "]
      client.close
      client.read_timeout = 5.milliseconds
      check "http: timeout", failure { client.get("/slow") }, "IO::TimeoutError: Read timed out"
      client.close
    end
  end

  def local : Nil
    left, right = UNIXSocket.pair
    left.puts "to the right"
    right.puts "to the left"
    check "pair", {right.gets, left.gets}, {"to the right", "to the left"}
    left.close
    check "pair: end", right.gets, nil
    right.close
  end

  # Uses servers of another program: one that sends back what it gets over TCP and UDP, and one for
  # HTTP.
  def others(tcp : Int32, udp : Int32, http : Int32) : Nil
    socket = TCPSocket.new(LOOPBACK, tcp)
    data = bytes(1_000_000)
    spawn do
      socket.write(data)
      socket.close_write
    end
    check "others: tcp", socket.getb_to_end == data, true
    socket.close
    socket = UDPSocket.new
    socket.read_timeout = 5.seconds
    socket.connect(LOOPBACK, udp)
    socket.send("datagram")
    check "others: udp", socket.receive, {"datagram", Socket::IPAddress.new(LOOPBACK, udp)}
    socket.close
    response = HTTP::Client.get("http://localhost:#{http}/file")
    check "others: http", {response.status_code, response.body}, {200, "served /file"}
  end

  # What a host that allows nothing makes of all this.
  def forbidden : Array(String)
    [
      failure { TCPSocket.new(LOOPBACK, 80) },
      failure { TCPServer.new(LOOPBACK, 0) },
      failure { UDPSocket.new.bind(LOOPBACK, 0) },
      failure { UDPSocket.new.send("x", to: Socket::IPAddress.new(LOOPBACK, 80)) },
      failure { Socket::Addrinfo.tcp("example.com", 80) },
      failure { HTTP::Client.get("http://#{LOOPBACK}/") },
    ]
  end
end
