# An IO allocates its buffers, and what it needs for an encoding, when they are first
# used. If that counted, everything that reads or writes characters in a loop would have
# to be prepared for garbage collections.

abstract class IO
  # Lazily initializes and returns the character encoder for this IO.
  private def encoder
    @encoder || ((encoding = @encoding) && awsm_encoder(encoding))
  end

  # Allocates the character `Encoder` for *encoding* without triggering interruption.
  @[NoInline]
  private def awsm_encoder(encoding : EncodingOptions) : Encoder
    Awsm::Bindings::Runtime.uninterrupted { @encoder = Encoder.new(encoding) }
  end

  # Lazily initializes and returns the character decoder for this IO.
  private def decoder
    @decoder || ((encoding = @encoding) && awsm_decoder(encoding))
  end

  # Allocates the character `Decoder` for *encoding* without triggering interruption.
  @[NoInline]
  private def awsm_decoder(encoding : EncodingOptions) : Decoder
    Awsm::Bindings::Runtime.uninterrupted { @decoder = Decoder.new(encoding) }
  end
end

module IO::Buffered
  # Lazily allocates and returns the input buffer without triggering GC interruption.
  private def in_buffer
    @in_buffer || (@in_buffer = Awsm::Bindings::Runtime.buffer(@buffer_size))
  end

  # Lazily allocates and returns the output buffer without triggering GC interruption.
  private def out_buffer
    @out_buffer || (@out_buffer = Awsm::Bindings::Runtime.buffer(@buffer_size))
  end
end

# What a hash leaves behind when it grows is never more than what it has then.
class Hash(K, V)
  # Resizes the hash table without triggering GC interruption.
  @[NoInline]
  private def resize : Nil
    Awsm::Bindings::Runtime.uninterrupted { previous_def }
  end
end

# `ARGF` opens each file once.
class IO::ARGF
  # Opens the next file from `ARGV` without triggering GC interruption.
  @[NoInline]
  private def read_next_argv
    Awsm::Bindings::Runtime.uninterrupted { previous_def }
  end
end

module Awsm::Bindings::Runtime
  # :nodoc:
  # Allocates an atomic byte buffer of *size* bytes quietly so callers need not be interruptible.
  @[NoInline]
  def self.buffer(size : Int32) : UInt8*
    __awsm_quiet
    GC.malloc_atomic(size.to_u32).as(UInt8*)
  end
end
