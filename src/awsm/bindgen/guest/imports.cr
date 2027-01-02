module Awsm::Bindgen
  # :nodoc:
  # Writes what a component can call: the imports of a world.
  class GuestImports
    # Name of the `lib` declaring imported core WebAssembly functions.
    NAME = "Imports"

    # Creates an import writer for *unit* in *plan*, emitting into *output*
    # using *layouts* and *endpoints*.
    def initialize(@plan : Plan, @unit : Unit, @output : Output, @layouts : Layouts, @endpoints : Endpoints)
      @library = Library.new(@unit.scope, NAME, @unit.key || "$root")
    end

    # Returns a `GuestTypes` resolver scoped to *scope* within the current unit.
    private def types(scope : Scope) : GuestTypes
      GuestTypes.new(@plan, @unit, scope, @layouts, @endpoints)
    end

    # Writes imported resource classes, free functions, and the backing `lib`.
    # *reserved* lists additional method names already taken in the module.
    def write(reserved : Array(String) = [] of String) : Nil
      @unit.resources.each { |resource| write_resource(resource) }
      names = Names.new(Names::METHODS + ["name", "new"] + reserved)
      @unit.free_functions.each { |function| write_function(function, names, @unit.scope, "self.") }
      @library.write(@output)
    end

    # Emits an `ImportedResource` subclass and its method wrappers for
    # *resource*.
    private def write_resource(resource : WIT::TypeDef) : Nil
      scope = @unit.scope(resource)
      types = types(scope)
      @output.docs(resource.metadata)
      @output.line("#") if resource.metadata.docs
      @output.comment("A handle to a resource of the host. Drop it when it is not needed any more.")
      @output.definition("class #{scope.name} < #{types.bindings("ImportedResource")}") do
        names = Names.new(Names::METHODS + ["drop", "drop_handle", "handle", "live?", "release"])
        @unit.methods(resource).each { |method| write_function(method, names, scope, "") }
        drop = @library.function("[resource-drop]#{resource.name}", CoreTypes::DROP, scope)
        @output.definition("protected def drop_handle(handle : #{types.external("Int32")}) : #{types.external("Nil")}") { @output.line("#{drop}(handle)") }
      end
    end

    # Emits a Crystal wrapper method for imported *function* in *scope* with
    # *receiver* prefix, allocating its method name from *names*.
    private def write_function(function : WIT::Function, names : Names, scope : Scope, receiver : String) : Nil
      signature = Signature.new(function, names)
      types = types(scope)
      @output.docs(function.metadata)
      @output.definition(signature.header(types, receiver: receiver)) { write_body(function, signature, types, scope) }
    end

    # Emits the body of an imported wrapper for *function* and *signature* in
    # *scope* using *types*, lowering arguments, calling the core import, and
    # lifting any result.
    private def write_body(function : WIT::Function, signature : Signature, types : GuestTypes, scope : Scope) : Nil
      abi = @layouts.signature(function, :lower, function.async?)
      name = function.async? ? "[async-lower]#{function.name}" : function.name
      core = @library.function(name, abi.core_type, scope)
      params = signature.params.map { |name, type| {type, name} }
      result = function.result
      simple = !abi.spill_params? && !abi.spill_result? && params.all? { |type, value| types.lower(type, value) }
      simple &&= result.nil? || !types.lift(result, ["_result"]).nil?
      # What starts later reads its arguments later. The addresses alone do not keep them,
      # unless they are in memory.
      held = function.async? && !abi.spill_params? ? params.select { |type, _| types.pointer?(type) } : [] of {WIT::Type, String}
      simple &&= held.empty?
      @output.line("_call = #{types.bindings("Call")}.new") unless simple
      held.each { |_, value| @output.line("_call.hold(#{value}.to_unsafe)") }
      values = GuestValues.new(types, @output)
      if abi.spill_params?
        # The object comes first, as in the list of parameters.
        params.unshift({function.params[0].type, "self"}) if function.kind.method?
        args = [values.give_in_memory(params)]
      else
        args = values.give(params)
        args.unshift("handle") if function.kind.method?
      end
      if result && abi.spill_result?
        address, returned = values.result_in_memory(result)
        args << address
      end
      call = args.empty? ? core : "#{core}(#{args.join(", ")})"
      if function.async?
        @output.line("#{types.bindings("Task")}.finish(#{call}, #{simple ? "nil" : "_call"})")
      elsif result && !returned
        @output.line("_result = #{call}") unless simple
        returned = values.receive([result], [simple ? call : "_result"])[0]
      else
        @output.line(call)
      end
      return @output.line(returned || "nil") if simple
      @output.line("_value = #{returned}") if returned
      @output.line("_call.free")
      @output.line(returned ? "_value" : "nil")
    end
  end

  # :nodoc:
  # Types of core functions that do not depend on the world.
  module CoreTypes
    # Shorthand for core WebAssembly value types.
    private alias Core = ::Awsm::Types::ValueType

    # Core signature `(i32) -> ()` used by resource drop and destructor builtins.
    DROP = ::Awsm::Types::FuncType.new([Core::I32], [] of Core)
    # Core signature `(i32) -> (i32)` used by resource `new` and `rep` builtins.
    CONVERT = ::Awsm::Types::FuncType.new([Core::I32], [Core::I32])
    # Core signature `(i32, i32, i32) -> (i32)` used by async export callbacks.
    CALLBACK = ::Awsm::Types::FuncType.new([Core::I32] * 3, [Core::I32])
  end
end
