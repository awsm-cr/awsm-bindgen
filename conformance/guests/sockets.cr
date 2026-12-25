# A program that uses the network of the host. Without arguments, it talks to itself.
{% if flag?(:wasm32) %}
  require "awsm-bindgen/runtime"
{% end %}
require "./network_checks"

if ARGV == ["serve"]
  # Until another program says that it is enough.
  finished = Channel(Nil).new
  server = HTTP::Server.new do |context|
    finished.send(nil) if context.request.path == "/stop"
    context.response.print "#{context.request.method} #{context.request.path}"
  end
  puts server.bind_tcp(NetworkChecks::LOOPBACK, 0).port
  STDOUT.flush
  spawn server.listen
  finished.receive
  # The answer has to arrive.
  sleep 50.milliseconds
  server.close
else
  NetworkChecks.run(ARGV).each { |line| puts line }
end
