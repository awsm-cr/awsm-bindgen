lib LibC
  fun abort : NoReturn
end

module Awsm::Bindings
  # :nodoc:
  # What is between the host and the code of a component.
  module Runtime
    # Runs the block for a call from the host. An exception that nothing rescues
    # ends the instance.
    @[AlwaysInline]
    def self.enter(& : -> T) : T forall T
      yield
    rescue error
      fail(error)
    end

    @[NoInline]
    private def self.fail(error : Exception) : NoReturn
      Crystal::System.print_error "Unhandled exception: %s\n", error.inspect_with_backtrace
      LibC.abort
    end
  end
end
