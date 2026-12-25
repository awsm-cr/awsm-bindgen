# Which specs of Crystal's standard library run in WebAssembly, and what they cannot do there.
module Groups
  # Files below `spec/std`, by the name of the group.
  SPECS = {
    "fibers" => %w(exception raise fiber concurrent channel concurrent/select sync/condition_variable sync/exclusive
      sync/mutex sync/rw_lock sync/shared atomic),
    "memory"  => %w(gc weak_ref wait_group mutex array hash deque set),
    "strings" => %w(string string_builder string_pool string_scanner string/utf16 string/grapheme char char/reader
      symbol regex regex/match_data),
    "data" => %w(json/builder json/lexer json/parser json/pull_parser csv/csv_build csv/csv_lex csv/csv_parse csv/csv
      enumerable indexable indexable/mutable iterator uuid tuple named_tuple option_parser path
      pretty_print proc record),
    "values" => %w(time/custom_formats time/format time/location time/span time/time uri/params uri/punycode reference
      object slice static_array semantic_version levenshtein random/isaac random/pcg32 random/secure
      bit_array bool box class comparable enum),
    "logs" => %w(log/broadcast_backend log/builder log/context log/dispatch log/env_config log/format log/io_backend
      log/log log/main log/metadata log/spec benchmark),
    "io" => %w(io/argf io/buffered io/byte_format io/delimited io/hexdump io/memory io/multi_writer io/sized
      io/stapled env errno file/tempfile math colorize base64 float pointer pointer/appender
      io/file_descriptor process/exit_reason process/status process/utils signal),
    "sockets" => %w(socket/address socket/addrinfo socket/socket socket/tcp_server socket/tcp_socket socket/udp_socket),
    "http"    => %w(http/chunked_content http/client/client http/cookie http/cookies http/formdata http/headers
      http/http http/params http/status http/server/request_processor http/server/response
      http/server/handlers/error_handler http/server/handlers/handler http/server/handlers/log_handler
      http/server/handlers/websocket_handler),
  }

  # What the programs have to do before the specs. Some break connections with an option
  # that WASI does not have.
  PREPARATIONS = {"http" => <<-CRYSTAL}
    require "http"
    class Socket
      def linger=(value : Int?)
        value
      end
    end

    CRYSTAL

  private DESCRIPTORS = "WASI cannot copy descriptors, or pass them on to other programs"
  private UNIX        = "WASI has no UNIX sockets"
  private INTERFACES  = "WASI does not know interfaces of the network"
  private OPTIONS     = "WASI has no such option for sockets"
  private PERMISSIONS = "WASI has no permissions of files"

  # Examples that cannot pass, by group, with the reason.
  KNOWN = {
    "strings" => {
      "String encode flushes the shift state (#11992)" => "the C library of the WASI SDK, like that of Alpine Linux, does not write this encoding",
    },
    "logs" => {
      "Log::IOBackend creates with defaults" => "Crystal's logs are written at once in WebAssembly",
    },
    "io" => {
      "File .tempfile creates and writes"                              => PERMISSIONS,
      "File .tempfile accepts single suffix argument"                  => PERMISSIONS,
      "File .tempfile accepts prefix and suffix arguments"             => PERMISSIONS,
      "IO::FileDescriptor #tty? returns false for null device"         => "WASI has no devices",
      "IO::FileDescriptor reopens"                                     => DESCRIPTORS,
      "IO::FileDescriptor close_on_exec can be disabled and reenabled" => DESCRIPTORS,
      "IO::FileDescriptor close_on_exec is copied on reopen"           => DESCRIPTORS,
    },
    "sockets" => {
      "Socket::Address .parse parses UNIX"                                   => UNIX,
      "Socket::UNIXAddress transforms into a C struct and back"              => UNIX,
      "Socket::UNIXAddress to_s"                                             => UNIX,
      "Socket::UNIXAddress #=="                                              => UNIX,
      "Socket::UNIXAddress accepts `Path` input"                             => UNIX,
      "Socket::UNIXAddress .parse parses relative"                           => UNIX,
      "Socket::UNIXAddress .parse parses relative subpath"                   => UNIX,
      "Socket::UNIXAddress .parse parses relative dot"                       => UNIX,
      "Socket::UNIXAddress .parse relative with"                             => UNIX,
      "Socket::UNIXAddress .parse parses absolute"                           => UNIX,
      "Socket::UNIXAddress .parse ignores params"                            => UNIX,
      "Socket =="                                                            => UNIX,
      "Socket .unix creates a unix socket"                                   => UNIX,
      "Socket sends datagram over unix socket"                               => UNIX,
      "Socket .set_blocking and .get_blocking"                               => "fibers wait for sockets, whatever this says",
      "Socket::IPAddress #zone_id looks up loopback interface index by name" => INTERFACES,
      "Socket::IPAddress #zone_id looks up loopback interface name by index" => INTERFACES,
      "UDPSocket supports IPv6 dual stack"                                   => OPTIONS,
      "UDPSocket using IPv4 joins and transmits to multicast groups"         => OPTIONS,
      "UDPSocket sends broadcast message"                                    => OPTIONS,
    },
    "http" => {
      "HTTP::Client retry does not affect implicit compression (#11354)" => "this needs zlib",
    },
  }

  # These may pass or fail.
  EITHER = [
    # Nothing uses the array that refers to the objects after the collection, so they are
    # garbage if the compiler notices. `churn` in guests/worker.cr tests what is used.
    "WeakRef(T) Referenced object should not be released",
    # The optimizer unrolls the loop that makes the objects. Each round then has a place of its
    # own on the stack, where the object stays until the example is over.
    "IO::FileDescriptor does not close if close_on_finalize is false",
    # Nothing uses the socket of the server, so it may be collected, and thus closed, before
    # the client has waited for long enough.
    "HTTP::Client tests write_timeout",
    # There are only some with IPv6.
    "UDPSocket using IPv6 joins and transmits to multicast groups",
    # The clock of WASI may not have advanced, so that this takes no time.
    "HTTP::LogHandler logs",
    "HTTP::LogHandler logs to custom logger",
    "HTTP::LogHandler log failed request",
  ]

  # Those that fail when the computer is busy may be tried again.
  TIMED = ["concurrent schedules intermitting sleeps"]
end
