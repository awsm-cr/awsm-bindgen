# Servers for components that connect to the host.
require "http/server"
require "socket"

module Servers
  # Starts them on the loopback interface, and returns their ports: one that sends back
  # what it gets over TCP, one that does so over UDP, and one for HTTP.
  def self.start : Array(String)
    tcp = TCPServer.new("127.0.0.1", 0)
    spawn { while client = tcp.accept?
      spawn echo(client)
    end }
    udp = UDPSocket.new
    udp.bind("127.0.0.1", 0)
    spawn { echo(udp) }
    http = HTTP::Server.new { |context| context.response.print "served #{context.request.path}" }
    address = http.bind_tcp("127.0.0.1", 0)
    spawn { http.listen }
    [tcp.local_address.port, udp.local_address.port, address.port].map(&.to_s)
  end

  private def self.echo(client : TCPSocket) : Nil
    IO.copy(client, client)
  rescue IO::Error
    # The other side may leave at any time.
  ensure
    client.close
  end

  private def self.echo(socket : UDPSocket) : Nil
    buffer = Bytes.new(65536)
    loop do
      size, address = socket.receive(buffer)
      socket.send(buffer[0, size], to: address)
    rescue IO::Error
      # The other side does not listen any more.
    end
  end
end
