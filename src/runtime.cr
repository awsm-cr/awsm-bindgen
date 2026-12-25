{% if !flag?(:docs) && compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
  {% raise "awsm-bindgen/runtime needs Crystal 1.22 or newer, not #{Crystal::VERSION}" %}
{% end %}

require "./awsm/bindings/guest/runtime/exceptions"
require "./awsm/bindings/guest/runtime/machine"
require "./awsm/bindings/guest/runtime/vector"
require "./awsm/bindings/guest/runtime/heap"
require "./awsm/bindings/guest/runtime/collector"
require "./awsm/bindings/guest/runtime/gc"
require "./awsm/bindings/guest/runtime/runtime"
require "./awsm/bindings/guest/runtime/allocation"
require "./awsm/bindings/guest/runtime/events"
require "./awsm/bindings/guest/runtime/fibers"
require "./awsm/bindings/guest/runtime/program"
require "./awsm/bindings/guest/runtime/buffers"
require "./awsm/bindings/guest/runtime/spec"
require "./awsm/bindings/guest/runtime/signals"
require "./awsm/bindings/guest/runtime/process"
require "./awsm/bindings/guest/runtime/signal"
require "./awsm/bindings/guest/runtime/pipes"
require "./awsm/bindings/guest/runtime/files"
require "./awsm/bindings/guest/runtime/encodings"
require "./awsm/bindings/guest/runtime/math"
require "./awsm/bindings/guest/runtime/unicode"

# Whatever writes to any `IO` can write to sockets if there are some. Programs that do not
# require them must not import them, so this only adds them to those that do.
macro finished
  {% if (socket = @top_level.constant("Socket")) && socket.has_constant?("Addrinfo") %}
    require "./awsm/bindings/guest/runtime/sockets"
  {% end %}
end
