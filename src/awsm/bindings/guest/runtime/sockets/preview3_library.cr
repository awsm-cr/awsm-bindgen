{% skip_file unless flag?(:wasm32) %}

# Core functions of `wasi:sockets` 0.3. The builder adds the interfaces to the world of a program
# that uses them (see `worlds/sockets-0.3.wit`).

module Awsm::Bindings::Runtime::Sockets::Preview3
  # :nodoc:
  # Low-level WASI 0.3 `wasi:sockets/types` TCP socket imports.
  @[Link(wasm_import_module: "wasi:sockets/types@0.3.0")]
  lib LibTCP
    fun create = "wasi:sockets/types@0.3.0![static]tcp-socket.create"(family : Int32, result : UInt8*)
    fun bind = "wasi:sockets/types@0.3.0![method]tcp-socket.bind"(socket : Int32, a0 : Int32, a1 : Int32, a2 : Int32, a3 : Int32, a4 : Int32, a5 : Int32, a6 : Int32, a7 : Int32, a8 : Int32, a9 : Int32, a10 : Int32, a11 : Int32, result : UInt8*)
    fun connect = "wasi:sockets/types@0.3.0![async-lower][method]tcp-socket.connect"(params : UInt8*, result : UInt8*) : Int32
    fun listen = "wasi:sockets/types@0.3.0![method]tcp-socket.listen"(socket : Int32, result : UInt8*)
    fun accept = "wasi:sockets/types@0.3.0![async-lower][stream-read-0][method]tcp-socket.listen"(stream : Int32, sockets : UInt8*, count : Int32) : Int32
    fun cancel_accept = "wasi:sockets/types@0.3.0![stream-cancel-read-0][method]tcp-socket.listen"(stream : Int32) : Int32
    fun drop_accept = "wasi:sockets/types@0.3.0![stream-drop-readable-0][method]tcp-socket.listen"(stream : Int32)
    fun send = "wasi:sockets/types@0.3.0![method]tcp-socket.send"(socket : Int32, stream : Int32) : Int32
    fun new_stream = "wasi:sockets/types@0.3.0![stream-new-0][method]tcp-socket.send" : Int64
    fun write = "wasi:sockets/types@0.3.0![async-lower][stream-write-0][method]tcp-socket.send"(stream : Int32, bytes : UInt8*, count : Int32) : Int32
    fun cancel_write = "wasi:sockets/types@0.3.0![stream-cancel-write-0][method]tcp-socket.send"(stream : Int32) : Int32
    fun drop_write = "wasi:sockets/types@0.3.0![stream-drop-writable-0][method]tcp-socket.send"(stream : Int32)
    fun receive = "wasi:sockets/types@0.3.0![method]tcp-socket.receive"(socket : Int32, result : Int32*)
    fun read = "wasi:sockets/types@0.3.0![async-lower][stream-read-0][method]tcp-socket.receive"(stream : Int32, bytes : UInt8*, count : Int32) : Int32
    fun cancel_read = "wasi:sockets/types@0.3.0![stream-cancel-read-0][method]tcp-socket.receive"(stream : Int32) : Int32
    fun drop_read = "wasi:sockets/types@0.3.0![stream-drop-readable-0][method]tcp-socket.receive"(stream : Int32)
    # Those of `send` have the same type.
    fun read_result = "wasi:sockets/types@0.3.0![async-lower][future-read-1][method]tcp-socket.receive"(future : Int32, result : UInt8*) : Int32
    fun cancel_result = "wasi:sockets/types@0.3.0![future-cancel-read-1][method]tcp-socket.receive"(future : Int32) : Int32
    fun drop_result = "wasi:sockets/types@0.3.0![future-drop-readable-1][method]tcp-socket.receive"(future : Int32)
    {% for name in %w(local-address remote-address keep-alive-enabled keep-alive-idle-time keep-alive-interval keep-alive-count receive-buffer-size send-buffer-size) %}
      fun {{ name.gsub(/-/, "_").id }} = "wasi:sockets/types@0.3.0![method]tcp-socket.get-{{ name.id }}"(socket : Int32, result : UInt8*)
    {% end %}
    {% for name in %w(listen-backlog-size keep-alive-idle-time keep-alive-interval receive-buffer-size send-buffer-size) %}
      fun set_{{ name.gsub(/-/, "_").id }} = "wasi:sockets/types@0.3.0![method]tcp-socket.set-{{ name.id }}"(socket : Int32, value : Int64, result : UInt8*)
    {% end %}
    {% for name in %w(keep-alive-enabled keep-alive-count) %}
      fun set_{{ name.gsub(/-/, "_").id }} = "wasi:sockets/types@0.3.0![method]tcp-socket.set-{{ name.id }}"(socket : Int32, value : Int32, result : UInt8*)
    {% end %}
    fun drop = "wasi:sockets/types@0.3.0![resource-drop]tcp-socket"(socket : Int32)
  end

  # :nodoc:
  # Low-level WASI 0.3 `wasi:sockets/types` UDP socket imports.
  @[Link(wasm_import_module: "wasi:sockets/types@0.3.0")]
  lib LibUDP
    fun create = "wasi:sockets/types@0.3.0![static]udp-socket.create"(family : Int32, result : UInt8*)
    {% for name in %w(bind connect) %}
      fun {{ name.id }} = "wasi:sockets/types@0.3.0![method]udp-socket.{{ name.id }}"(socket : Int32, a0 : Int32, a1 : Int32, a2 : Int32, a3 : Int32, a4 : Int32, a5 : Int32, a6 : Int32, a7 : Int32, a8 : Int32, a9 : Int32, a10 : Int32, a11 : Int32, result : UInt8*)
    {% end %}
    fun send = "wasi:sockets/types@0.3.0![async-lower][method]udp-socket.send"(params : UInt8*, result : UInt8*) : Int32
    fun receive = "wasi:sockets/types@0.3.0![async-lower][method]udp-socket.receive"(socket : Int32, result : UInt8*) : Int32
    {% for name in %w(local-address remote-address receive-buffer-size send-buffer-size) %}
      fun {{ name.gsub(/-/, "_").id }} = "wasi:sockets/types@0.3.0![method]udp-socket.get-{{ name.id }}"(socket : Int32, result : UInt8*)
    {% end %}
    {% for name in %w(receive-buffer-size send-buffer-size) %}
      fun set_{{ name.gsub(/-/, "_").id }} = "wasi:sockets/types@0.3.0![method]udp-socket.set-{{ name.id }}"(socket : Int32, value : Int64, result : UInt8*)
    {% end %}
    fun drop = "wasi:sockets/types@0.3.0![resource-drop]udp-socket"(socket : Int32)
  end

  # :nodoc:
  # Low-level WASI 0.3 `wasi:sockets/ip-name-lookup` imports.
  @[Link(wasm_import_module: "wasi:sockets/ip-name-lookup@0.3.0")]
  lib Lookup
    fun resolve = "wasi:sockets/ip-name-lookup@0.3.0![async-lower]resolve-addresses"(name : UInt8*, size : Int32, result : UInt8*) : Int32
  end
end
