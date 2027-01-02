module Awsm::Bindgen
  # :nodoc:
  # Writes what a component implements: the exports of a world.
  class Exports
    # Creates an export writer for *plan* targeting *output*.
    def initialize(@plan : Plan, @output : Output)
    end

    # Writes the wrapper class for an exported interface *unit*.
    def write_interface(unit : Unit) : Nil
      @output.docs(unit.item.metadata)
      @output.line("#") if unit.item.metadata.docs
      @output.comment("The interface `#{unit.key}` of an instance.")
      @output.definition("class #{unit.scope.name}") do
        HostDefinitions.new(@plan, unit, @output).write
        unit.resources.each { |resource| write_resource(unit, resource) }
        types = HostTypes.new(@plan, unit, unit.scope, "@context")
        write_lookup(unit, types)
        @output.line("# :nodoc:")
        @output.definition("def initialize(@context : #{types.bindings("Context")})") { }
        write_functions(unit.free_functions, types, "#{unit.key}#")
      end
    end

    # Emits the `.from?` lookup helper on an exported interface class for *unit*
    # using *types*, allowing hosts to probe optional exports.
    private def write_lookup(unit : Unit, types : HostTypes) : Nil
      @output.comment("The interface of an instance of `component`, or nil if that does not export it. Other than `instantiate`,")
      @output.comment("this does not need the component to export everything that the world does.")
      @output.line("#")
      @output.comment("Raises `Awsm::Component::LinkError` if the component exports something else by that name.")
      @output.definition("def self.from?(instance : #{types.runtime("Instance")}, component : #{types.runtime("CompiledComponent")}) : self?") do
        @output.line("new(#{types.bindings("Context")}.new(instance.store, instance)) if WORLD.exported?(component, #{unit.key.inspect})")
      end
    end

    # Emits a `GuestResource` subclass for an exported *resource* in *unit*.
    private def write_resource(unit : Unit, resource : WIT::TypeDef) : Nil
      scope = unit.scope(resource)
      types = HostTypes.new(@plan, unit, scope, "@context")
      @output.docs(resource.metadata)
      @output.line("#") if resource.metadata.docs
      @output.comment("A handle to a resource of the component. Drop it when it is not needed any more.")
      @output.definition("class #{scope.name} < #{types.bindings("GuestResource")}") do
        write_functions(unit.methods(resource), types, "#{unit.key}#", {"drop", "handle"})
      end
    end

    # Emits typed wrapper methods for *functions* using *types*, calling into
    # the component under export *path* while avoiding *reserved* method names
    # and tracking allocations in *names*.
    private def write_functions(functions : Array(WIT::Function), types : HostTypes, path : String, reserved = [] of String, names = Names.new(Names::METHODS + reserved.to_a)) : Nil
      functions.each do |function|
        signature = Signature.new(function, names)
        @output.docs(function.metadata)
        @output.definition(signature.header(types)) do
          args = signature.params.map { |name, type| types.lower(type, name) }
          args.unshift("handle") if function.kind.method?
          call = "@context.call(#{args.unshift("#{path}#{function.name}".inspect).join(", ")})"
          result = function.result
          @output.line(result ? types.lift(result, call) : call)
        end
      end
    end

    # Writes the class for instances of the world.
    def write_instance : Nil
      scope = @plan.root.reserved("Instance")
      types = HostTypes.new(@plan, @plan.main, scope, "@context")
      # Interfaces are kept in variables of the same name, which `context` is taken for.
      names = Names.new(Names::METHODS + ["untyped", "context"])
      interfaces = accessors(names)
      @output.comment("An instance of a component for the world `#{@plan.world.name}`.")
      @output.definition("class Instance") do
        interfaces.each do |name, unit|
          @output.comment("The exported interface `#{unit.key}`.")
          @output.line("getter #{name} : #{scope.reference(unit.scope)}")
          @output.gap
        end
        @output.comment("The instance with untyped exports.")
        @output.line("getter untyped : #{types.runtime("Instance")}")
        @output.gap
        @output.line("# :nodoc:")
        @output.definition("def initialize(@untyped : #{types.runtime("Instance")})") do
          @output.line("@context = #{types.bindings("Context")}.new(@untyped.store, @untyped)")
          interfaces.each { |name, unit| @output.line("@#{name} = #{scope.reference(unit.scope)}.new(@context)") }
        end
        write_functions(@plan.functions, types, "", names: names)
      end
    end

    # Computes accessor method names for the exported interfaces using *names*.
    # Includes the package prefix only when several interfaces share a short name.
    private def accessors(names : Names) : Array({String, Unit})
      short = @plan.exports.map { |unit| unit.item.as(WIT::Interface).name.try { |name| unit.key.try(&.includes?('/')) ? name : nil } || unit.key.not_nil! }
      counts = short.tally
      @plan.exports.zip(short).map do |unit, name|
        name = unit.key.not_nil!.partition('@').first if counts[name] > 1
        {names.allocate(Names.method(name)), unit}
      end
    end
  end
end
