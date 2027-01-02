module Awsm::Bindings
  # A resource that a component implements, as seen by the host. The generated
  # subclasses have its methods.
  #
  # A handle returned by the component belongs to the host, which has to `#drop`
  # it or give it back to the component.
  #
  # ```
  # resource = world.make_resource
  # begin
  #   resource.do_work
  # ensure
  #   resource.drop
  # end
  # ```
  abstract class GuestResource
    # :nodoc:
    # Wraps an untyped component resource *handle* with its execution *context*.
    def initialize(@handle : Component::Resource, @context : Context)
    end

    # The untyped handle. Raises `Awsm::Component::ValueError` after the resource
    # was dropped or given away, as all methods do.
    def handle : Component::Resource
      return @handle if @handle.live?
      raise Component::ValueError.new("the handle to #{@handle.type} was dropped or given away")
    end

    # Destroys the resource.
    def drop : Nil
      @context.store.drop(handle)
    end
  end
end
