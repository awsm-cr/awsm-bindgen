{% skip_file unless flag?(:wasm32) %}

# Core functions of `wasi:sockets` 0.2, and what these need of `wasi:io`. The builder adds the
# interfaces to the world of a program that uses them (see `worlds/sockets-0.2.wit`).
#
# Functions with a `result` store it where the last parameter says: first whether it is an
# error, and then the value or the error.

module Awsm::Bindings::Runtime::Sockets::Preview2
  # :nodoc:
  # Low-level WASI 0.2 `wasi:io/poll` imports.
  @[Link(wasm_import_module: "wasi:io/poll@0.2.12")]
  lib Poll
    fun poll = "wasi:io/poll@0.2.12!poll"(pollables : Int32*, count : Int32, result : Int32*)
    fun ready = "wasi:io/poll@0.2.12![method]pollable.ready"(pollable : Int32) : Int32
    fun drop = "wasi:io/poll@0.2.12![resource-drop]pollable"(pollable : Int32)
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:clocks/monotonic-clock` imports.
  @[Link(wasm_import_module: "wasi:clocks/monotonic-clock@0.2.12")]
  lib Clock
    fun subscribe = "wasi:clocks/monotonic-clock@0.2.12!subscribe-duration"(nanoseconds : Int64) : Int32
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:io/error` imports.
  @[Link(wasm_import_module: "wasi:io/error@0.2.12")]
  lib Failure
    fun debug_string = "wasi:io/error@0.2.12![method]error.to-debug-string"(error : Int32, result : Int32*)
    fun drop = "wasi:io/error@0.2.12![resource-drop]error"(error : Int32)
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:io/streams` imports.
  @[Link(wasm_import_module: "wasi:io/streams@0.2.12")]
  lib Streams
    fun read = "wasi:io/streams@0.2.12![method]input-stream.read"(stream : Int32, size : Int64, result : UInt8*)
    fun subscribe_input = "wasi:io/streams@0.2.12![method]input-stream.subscribe"(stream : Int32) : Int32
    fun drop_input = "wasi:io/streams@0.2.12![resource-drop]input-stream"(stream : Int32)
    fun check_write = "wasi:io/streams@0.2.12![method]output-stream.check-write"(stream : Int32, result : UInt8*)
    fun write = "wasi:io/streams@0.2.12![method]output-stream.write"(stream : Int32, bytes : UInt8*, size : Int32, result : UInt8*)
    fun flush = "wasi:io/streams@0.2.12![method]output-stream.flush"(stream : Int32, result : UInt8*)
    fun subscribe_output = "wasi:io/streams@0.2.12![method]output-stream.subscribe"(stream : Int32) : Int32
    fun drop_output = "wasi:io/streams@0.2.12![resource-drop]output-stream"(stream : Int32)
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:sockets/instance-network` imports.
  @[Link(wasm_import_module: "wasi:sockets/instance-network@0.2.12")]
  lib Network
    fun instance_network = "wasi:sockets/instance-network@0.2.12!instance-network" : Int32
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:sockets/ip-name-lookup` imports.
  @[Link(wasm_import_module: "wasi:sockets/ip-name-lookup@0.2.12")]
  lib Lookup
    fun resolve = "wasi:sockets/ip-name-lookup@0.2.12!resolve-addresses"(network : Int32, name : UInt8*, size : Int32, result : UInt8*)
    fun next = "wasi:sockets/ip-name-lookup@0.2.12![method]resolve-address-stream.resolve-next-address"(stream : Int32, result : UInt8*)
    fun subscribe = "wasi:sockets/ip-name-lookup@0.2.12![method]resolve-address-stream.subscribe"(stream : Int32) : Int32
    fun drop = "wasi:sockets/ip-name-lookup@0.2.12![resource-drop]resolve-address-stream"(stream : Int32)
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:sockets/tcp-create-socket` imports.
  @[Link(wasm_import_module: "wasi:sockets/tcp-create-socket@0.2.12")]
  lib CreateTCP
    fun create = "wasi:sockets/tcp-create-socket@0.2.12!create-tcp-socket"(family : Int32, result : UInt8*)
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:sockets/udp-create-socket` imports.
  @[Link(wasm_import_module: "wasi:sockets/udp-create-socket@0.2.12")]
  lib CreateUDP
    fun create = "wasi:sockets/udp-create-socket@0.2.12!create-udp-socket"(family : Int32, result : UInt8*)
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:sockets/tcp` imports.
  @[Link(wasm_import_module: "wasi:sockets/tcp@0.2.12")]
  lib LibTCP
    {% for name in %w(bind connect) %}
      fun start_{{ name.id }} = "wasi:sockets/tcp@0.2.12![method]tcp-socket.start-{{ name.id }}"(socket : Int32, network : Int32, a0 : Int32, a1 : Int32, a2 : Int32, a3 : Int32, a4 : Int32, a5 : Int32, a6 : Int32, a7 : Int32, a8 : Int32, a9 : Int32, a10 : Int32, a11 : Int32, result : UInt8*)
    {% end %}
    fun start_listen = "wasi:sockets/tcp@0.2.12![method]tcp-socket.start-listen"(socket : Int32, result : UInt8*)
    {% for name in %w(finish-bind finish-connect finish-listen accept local-address remote-address keep-alive-enabled keep-alive-idle-time keep-alive-interval keep-alive-count receive-buffer-size send-buffer-size) %}
      fun {{ name.gsub(/-/, "_").id }} = "wasi:sockets/tcp@0.2.12![method]tcp-socket.{{ name.id }}"(socket : Int32, result : UInt8*)
    {% end %}
    {% for name in %w(listen-backlog-size keep-alive-idle-time keep-alive-interval receive-buffer-size send-buffer-size) %}
      fun set_{{ name.gsub(/-/, "_").id }} = "wasi:sockets/tcp@0.2.12![method]tcp-socket.set-{{ name.id }}"(socket : Int32, value : Int64, result : UInt8*)
    {% end %}
    {% for name in %w(keep-alive-enabled keep-alive-count) %}
      fun set_{{ name.gsub(/-/, "_").id }} = "wasi:sockets/tcp@0.2.12![method]tcp-socket.set-{{ name.id }}"(socket : Int32, value : Int32, result : UInt8*)
    {% end %}
    fun shutdown = "wasi:sockets/tcp@0.2.12![method]tcp-socket.shutdown"(socket : Int32, how : Int32, result : UInt8*)
    fun subscribe = "wasi:sockets/tcp@0.2.12![method]tcp-socket.subscribe"(socket : Int32) : Int32
    fun drop = "wasi:sockets/tcp@0.2.12![resource-drop]tcp-socket"(socket : Int32)
  end

  # :nodoc:
  # Low-level WASI 0.2 `wasi:sockets/udp` imports.
  @[Link(wasm_import_module: "wasi:sockets/udp@0.2.12")]
  lib LibUDP
    fun start_bind = "wasi:sockets/udp@0.2.12![method]udp-socket.start-bind"(socket : Int32, network : Int32, a0 : Int32, a1 : Int32, a2 : Int32, a3 : Int32, a4 : Int32, a5 : Int32, a6 : Int32, a7 : Int32, a8 : Int32, a9 : Int32, a10 : Int32, a11 : Int32, result : UInt8*)
    fun stream = "wasi:sockets/udp@0.2.12![method]udp-socket.stream"(socket : Int32, connected : Int32, a0 : Int32, a1 : Int32, a2 : Int32, a3 : Int32, a4 : Int32, a5 : Int32, a6 : Int32, a7 : Int32, a8 : Int32, a9 : Int32, a10 : Int32, a11 : Int32, result : UInt8*)
    {% for name in %w(finish-bind local-address remote-address receive-buffer-size send-buffer-size) %}
      fun {{ name.gsub(/-/, "_").id }} = "wasi:sockets/udp@0.2.12![method]udp-socket.{{ name.id }}"(socket : Int32, result : UInt8*)
    {% end %}
    {% for name in %w(receive-buffer-size send-buffer-size) %}
      fun set_{{ name.gsub(/-/, "_").id }} = "wasi:sockets/udp@0.2.12![method]udp-socket.set-{{ name.id }}"(socket : Int32, value : Int64, result : UInt8*)
    {% end %}
    fun subscribe = "wasi:sockets/udp@0.2.12![method]udp-socket.subscribe"(socket : Int32) : Int32
    fun drop = "wasi:sockets/udp@0.2.12![resource-drop]udp-socket"(socket : Int32)
    fun receive = "wasi:sockets/udp@0.2.12![method]incoming-datagram-stream.receive"(stream : Int32, count : Int64, result : UInt8*)
    fun subscribe_incoming = "wasi:sockets/udp@0.2.12![method]incoming-datagram-stream.subscribe"(stream : Int32) : Int32
    fun drop_incoming = "wasi:sockets/udp@0.2.12![resource-drop]incoming-datagram-stream"(stream : Int32)
    fun check_send = "wasi:sockets/udp@0.2.12![method]outgoing-datagram-stream.check-send"(stream : Int32, result : UInt8*)
    fun send = "wasi:sockets/udp@0.2.12![method]outgoing-datagram-stream.send"(stream : Int32, datagrams : UInt8*, count : Int32, result : UInt8*)
    fun subscribe_outgoing = "wasi:sockets/udp@0.2.12![method]outgoing-datagram-stream.subscribe"(stream : Int32) : Int32
    fun drop_outgoing = "wasi:sockets/udp@0.2.12![resource-drop]outgoing-datagram-stream"(stream : Int32)
  end
end
