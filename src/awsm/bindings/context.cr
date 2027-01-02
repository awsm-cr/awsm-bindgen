module Awsm::Bindings
  # :nodoc:
  # Where values come from and go to.
  struct Context
    # Returns the component store owning this context.
    getter store : Component::Store
    @instance : Component::Instance?

    # Creates a new context bound to *store* and an optional *instance*.
    def initialize(@store : Component::Store, @instance : Component::Instance? = nil)
    end

    # Calls an exported function.
    def call(path : String, *args) : Component::Value?
      instance = @instance || raise Component::ValueError.new("there is no instance to call")
      values = Array(Component::Value).new(args.size)
      args.each { |arg| values << arg }
      instance.call(path, values)
    end

    # Runs what writes to a stream or future on a fiber of its own, and closes
    # the writing end afterwards.
    def produce(name : String, writer : Component::CopyEndHandle, &block : ->) : Nil
      store = @store
      store.exclusive do
        store.start_host_operation(name, -> { block.call; nil }) { writer.close }
      end
    end
  end
end
