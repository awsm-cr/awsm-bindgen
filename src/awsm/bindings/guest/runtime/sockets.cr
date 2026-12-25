{% skip_file unless flag?(:wasm32) %}

require "../memory"
require "./sockets/address"
require "./sockets/table"
require "./sockets/addrinfo"
{% if Awsm::Bindings::Runtime.has_constant?(:ASYNCHRONOUS) %}
  require "./sockets/preview3"
{% else %}
  require "./sockets/preview2"
{% end %}
require "./sockets/system"
