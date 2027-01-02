module Awsm::Bindgen
  # :nodoc:
  # Writes what a host implements: the imports of a world.
  class Imports
    @host : Array(Signature)
    @methods : Hash(WIT::TypeDef, Array(Signature))

    # Creates an import writer for *unit* within *plan*, emitting into *output*.
    def initialize(@plan : Plan, @unit : Unit, @output : Output)
      @types = HostTypes.new(@plan, @unit, @unit.scope, "_context")
      @host = signatures(@unit.free_functions)
      @methods = @unit.resources.to_h { |resource| {resource, signatures(@unit.methods(resource), ["drop"])} }
    end

    # Builds `Signature` wrappers for *functions*, avoiding *reserved* method
    # names and reserving the `caller` parameter name.
    private def signatures(functions : Array(WIT::Function), reserved = [] of String) : Array(Signature)
      names = Names.new(Names::METHODS + reserved)
      functions.map { |function| Signature.new(function, names, {"caller"}) }
    end

    # Whether the host has to provide an object that implements functions.
    def host? : Bool
      !@host.empty?
    end

    # Whether there is nothing that can be implemented in different ways.
    def types_only? : Bool
      !host? && @methods.empty? && @unit.resource_aliases.empty?
    end

    # Emits resource modules (or external handle aliases) and the `Host` trait
    # module for the unit.
    def write : Nil
      return write_handles if @unit.external?
      @methods.each { |resource, methods| write_resource(resource, methods) }
      write_host if host?
    end

    # Emits `Awsm::Component::Resource` aliases for resources belonging to an
    # external interface.
    private def write_handles : Nil
      @methods.each_key do |resource|
        @output.docs(resource.metadata)
        @output.line("alias #{@unit.scope(resource).name} = #{@types.runtime("Resource")}")
        @output.gap
      end
    end

    # Returns the `caller` parameter declaration string using *types*.
    private def caller_param(types : HostTypes) : String
      "caller : #{types.runtime("Caller")}"
    end

    # Emits a host-implemented resource module for *resource* with its abstract
    # *methods* and default `#drop` hook.
    private def write_resource(resource : WIT::TypeDef, methods : Array(Signature)) : Nil
      scope = @unit.scope(resource)
      types = HostTypes.new(@plan, @unit, scope)
      @output.docs(resource.metadata)
      @output.line("#") if resource.metadata.docs
      @output.comment("A resource of the host. Include this in a class to implement it.")
      @output.definition("module #{scope.name}") do
        @output.line("# :nodoc:")
        @output.line("TYPE = #{types.runtime("HostResource")}(#{scope.reference(scope)}).new(#{resource.name.inspect}, &.drop)")
        @output.gap
        write_abstract(methods, types)
        @output.comment("Called when the component drops its last handle.")
        @output.block("def drop : #{types.external("Nil")}") { }
      end
    end

    # Emits the `Host` module declaring abstract methods for the unit's free
    # functions.
    private def write_host : Nil
      scope = @unit.scope.reserved("Host")
      types = HostTypes.new(@plan, @unit, scope)
      @output.comment("What the host implements for #{description}.")
      @output.definition("module Host") { write_abstract(@host, types) }
    end

    # Returns a human-readable description of the interface or world for doc
    # comments in generated bindings.
    private def description : String
      @unit.key.try { |key| "the interface `#{key}`" } || "the world `#{@plan.world.name}` itself"
    end

    # Emits abstract method declarations for *signatures* using *types*.
    private def write_abstract(signatures : Array(Signature), types : HostTypes) : Nil
      signatures.each do |signature|
        @output.docs(signature.function.metadata)
        @output.line("abstract #{signature.header(types, caller_param(types))}")
        @output.gap
      end
    end

    # Writes the methods that define the unit's functions and resources in a
    # linker. The block writes further definitions.
    def write_link(& : ->) : Nil
      linker = "linker : #{@types.runtime("Linker")}"
      if host?
        host = @types.external("Nil")
        @output.comment("Lets components that are linked with `linker` import #{description}, as implemented by `host`.")
        @output.definition("def self.link(#{linker}, host : Host) : #{host}") { @output.line("link(linker) { host.as(Host) }") }
        @output.comment("The same with a host that is chosen for each call, such as one from `caller.data`.")
        @output.definition("def self.link(#{linker}, &host : #{@types.runtime("Caller")} -> Host) : #{host}") do
          write_definitions
          yield
        end
      else
        @output.comment("Lets components that are linked with `linker` import #{description}.")
        @output.definition("def self.link(#{linker}) : #{@types.external("Nil")}") do
          write_definitions
          yield
        end
      end
    end

    # Emits the linker registration body for the unit's resources and functions.
    private def write_definitions : Nil
      return write_items("linker") unless key = @unit.key
      @output.block("linker.interface(#{key.inspect}) do |interface|") { write_items("interface") }
    end

    # Emits resource and function registrations onto *target* (`linker` or
    # `interface`).
    private def write_items(target : String) : Nil
      @unit.types.each_value do |resource|
        next unless resource.resource?
        original, unit = @plan.original(resource, @unit)
        if unit.external?
          type = "#{world}.external(linker, #{unit.key.inspect}, #{original.name.inspect})"
          @output.line("#{target}.item(#{resource.name.inspect}, #{type})")
        else
          @output.line("#{target}.resource(#{resource.name.inspect}, #{@types.name(resource)}::TYPE)")
        end
      end
      @host.each { |signature| write_function(target, signature, "host.call(caller)", 0) }
      @methods.each do |resource, methods|
        methods.each { |signature| write_function(target, signature, "#{@types.name(resource)}::TYPE.get(args[0])", 1) }
      end
    end

    # Returns a reference to the root `WORLD` constant from the current unit's
    # scope.
    private def world : String
      @unit.scope.reference(@plan.root, "WORLD")
    end

    # Emits a linker function registration on *target* for *signature*, calling
    # it on *receiver* and skipping *offset* leading arguments for methods.
    private def write_function(target : String, signature : Signature, receiver : String, offset : Int32) : Nil
      function = signature.function
      return write_direct(target, signature, receiver) if direct?(function)
      define = function.async? ? "concurrent_func" : "func"
      name = function.name.inspect
      @output.block("#{target}.#{define}(#{name}, #{world}.import(#{@unit.key.inspect}, #{name}#{", linker" if @plan.imports.any?(&.external?)})) do |caller, args|") do
        @output.line("_context = #{@types.bindings("Context")}.new(caller.store)")
        args = signature.params.map_with_index { |(_, type), i| @types.lift(type, "args[#{i + offset}]") }
        call = "#{receiver}.#{signature.name}(#{args.unshift("caller").join(", ")})"
        if result = function.result
          @output.line("_result = #{call}")
          @output.line("#{@types.lower(result, "_result")}.as(#{@types.runtime("Value")}?)")
        else
          @output.line(call)
          @output.line("nil")
        end
      end
    end

    # Returns whether *function* can operate directly on component memory via
    # `direct_func`. Other functions may need their own fiber or pass handles.
    private def direct?(function : WIT::Function) : Bool
      !function.async? && @plan.direct?(function.result) && function.params.all? { |param| @plan.direct?(param.type) }
    end

    # Emits a `direct_func` linker registration on *target* for *signature*,
    # invoking it on *receiver* with direct-memory argument reads and result
    # writes.
    private def write_direct(target : String, signature : Signature, receiver : String) : Nil
      function = signature.function
      name = function.name.inspect
      @output.block("#{target}.direct_func(#{name}, #{world}.import(#{@unit.key.inspect}, #{name}#{", linker" if @plan.imports.any?(&.external?)})) do |direct|") do
        @output.line("caller = direct.caller")
        args = signature.params.map_with_index { |(_, type), i| @types.read(type, "direct[#{i}]") }
        call = "#{receiver}.#{signature.name}(#{args.unshift("caller").join(", ")})"
        if result = function.result
          @output.line("_result = #{call}")
          @output.line(@types.write(result, "_result", "direct.result"))
        else
          @output.line(call)
        end
      end
    end
  end
end
