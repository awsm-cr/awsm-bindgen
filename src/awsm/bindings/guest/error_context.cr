module Awsm::Bindings
  # An `error-context`: why a stream or future ended, for humans to read.
  #
  # ```
  # err = Awsm::Bindings::ErrorContext.new("connection reset")
  # puts err.message
  # err.drop
  # ```
  class ErrorContext
    # :nodoc:
    # Returns the underlying component model error-context handle.
    getter handle : Int32

    # :nodoc:
    # Wraps an existing component model error-context *handle*.
    def initialize(*, @handle : Int32)
    end

    # The host may shorten the message or drop it.
    def initialize(message : String)
      @handle = Intrinsics.error_context_new(Memory.address(message.to_unsafe), message.bytesize)
    end

    # Returns the debug message associated with this error context.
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
