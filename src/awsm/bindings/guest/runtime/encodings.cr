{% skip_file unless flag?(:wasm32) %}

# The C library of the WASI SDK converts text like the one of Alpine Linux, but Crystal's
# standard library does not know that.

# :nodoc:
struct Crystal::Iconv
  # Opens an `iconv` conversion descriptor from *from* to *to*, handling `:skip` for WASI SDK's musl `iconv`.
  def initialize(from : String, to : String, invalid : Symbol? = nil)
    # The usual suffix `//IGNORE` is not known. Instead, `#handle_invalid` skips bytes.
    @skip_invalid = invalid == :skip
    @iconv = LibC.iconv_open(to, from)
    return unless @iconv.address == ERROR
    raise RuntimeError.from_errno("iconv_open") unless Errno.value == Errno::EINVAL
    names = [from, to]
    names.delete("UTF-8") unless from == to
    raise ArgumentError.new("Invalid encoding: #{names.join(" -> ")}")
  end
end
