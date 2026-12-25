module Awsm::Bindings
  # An `error-context`: why a stream or future ended, for humans to read.
  class ErrorContext
    # :nodoc:
    getter handle : Int32

    # :nodoc:
    def initialize(*, @handle : Int32)
    end

    # The host may shorten the message or drop it.
    def initialize(message : String)
      @handle = Intrinsics.error_context_new(Memory.address(message.to_unsafe), message.bytesize)
    end

    def message : String
      result = uninitialized StaticArray(Int32, 2)
      Intrinsics.error_context_debug_message(@handle, Memory.address(result.to_unsafe))
      Memory.string(result[0], result[1])
    end

    # Lets go of the error. It must not be used afterwards.
    def drop : Nil
      Intrinsics.error_context_drop(@handle)
    end
  end
end
