module Awsm::Bindgen
  # :nodoc:
  # Writes what a component implements: the exports of a world.
  class GuestExports
    # Name of the `lib` declaring canonical builtins for exported functions.
    BUILTINS = "Builtins"
    # Name of the module declaring abstract methods the component implements.
    GUEST = "Guest"

    @functions : Array(Signature)
    @methods : Hash(WIT::TypeDef, Array(Signature))

    # Creates an export writer for *functions* in *unit* within *plan*.
    # *unit* gives types a meaning, and *key* is the exported interface name or
    # `nil` for world-level functions. Module declarations are written to
    # *output*; top-level core export functions are written to *definitions*
    # using *layouts*, *endpoints*, and *symbols*.
    def initialize(@plan : Plan, @unit : Unit, functions : Array(WIT::Function), @key : String?, @output : Output, @definitions : Output,
                   @layouts : Layouts, @endpoints : Endpoints, @symbols : Symbols)
      @library = Library.new(@unit.scope, BUILTINS, "[export]#{@key || "$root"}")
      names = Names.new(Names::METHODS)
      @functions = functions.reject(&.kind.method?).map { |function| Signature.new(function, names) }
      resources = @key ? @unit.resources : [] of WIT::TypeDef
      @methods = resources.to_h do |resource|
        names = Names.new(Names::METHODS + ["drop"])
        {resource, @unit.methods(resource).map { |method| Signature.new(method, names) }}
      end
    end

    # Returns a `GuestTypes` resolver scoped to *scope* within the current unit.
    private def types(scope : Scope) : GuestTypes
      GuestTypes.new(@plan, @unit, scope, @layouts, @endpoints)
    end

    # Writes the modules to include, and the core functions.
    def write : Nil
      @methods.each { |resource, methods| write_resource(resource, methods) }
      write_guest unless @functions.empty?
      outside = Scope.new("")
      @functions.each { |signature| write_export(signature, outside, "#{outside.reference(@unit.scope)}.guest") }
      @library.write(@output)
    end

    # Emits a component-implemented resource module, destructor export, and
    # method exports for *resource* and its *methods*.
    private def write_resource(resource : WIT::TypeDef, methods : Array(Signature)) : Nil
      scope = @unit.scope(resource)
      types = types(scope)
      @output.docs(resource.metadata)
      @output.line("#") if resource.metadata.docs
      @output.comment("A resource of the component. Include this in a class to implement it.")
      @output.definition("module #{scope.name}") do
        builtins = { {"new", CoreTypes::CONVERT}, {"rep", CoreTypes::CONVERT}, {"drop", CoreTypes::DROP} }.map do |name, type|
          "->#{@library.function("[resource-#{name}]#{resource.name}", type, scope)}(#{types.external("Int32")})"
        end
        @output.line("# :nodoc:")
        @output.line("TYPE = #{types.bindings("ExportedResource")}(#{scope.reference(scope)}).new(#{builtins.join(", ")})")
        @output.gap
        write_abstract(methods, types)
        @output.comment("Called when the last handle is dropped, unless the component got the resource back.")
        @output.block("def drop : #{types.external("Nil")}") { }
      end
      outside = Scope.new("")
      type = "#{outside.reference(scope)}::TYPE"
      write_entry("#{@key}#[dtor]#{resource.name}", CoreTypes::DROP) { @definitions.line("#{type}.destroy(p0)") }
      methods.each { |signature| write_export(signature, outside, nil) }
    end

    # Emits the `Guest` module, `.implement` registration method, and `.guest`
    # accessor for the unit's exported functions.
    private def write_guest : Nil
      types = types(@unit.scope.reserved(GUEST))
      none = types(@unit.scope).external("Nil")
      what = @key ? "the interface `#{@key}`" : "the world `#{@plan.world.name}` itself"
      @output.comment("What the component implements for #{what}.")
      @output.definition("module #{GUEST}") { write_abstract(@functions, types) }
      @output.line("@@guest : #{GUEST}?")
      @output.gap
      @output.comment("Exports #{what}, as implemented by `guest`. Do this at the top level of the program, which runs before the host can call anything.")
      @output.definition("def self.implement(guest : #{GUEST}) : #{none}") { @output.line("@@guest = guest") }
      @output.line("# :nodoc:")
      @output.definition("def self.guest : #{GUEST}") { @output.line("@@guest || raise(#{"nothing implements #{what.delete('`')}".inspect})") }
    end

    # Emits abstract method declarations for *signatures* using *types*.
    private def write_abstract(signatures : Array(Signature), types : GuestTypes) : Nil
      signatures.each do |signature|
        @output.docs(signature.function.metadata)
        @output.line("abstract #{signature.header(types)}")
        @output.gap
      end
    end

    # Writes the core export function (and post-return cleanup if needed) for
    # *signature* referenced from *outside*. A method is called on its first
    # parameter; free functions are called on *receiver*.
    private def write_export(signature : Signature, outside : Scope, receiver : String?) : Nil
      function = signature.function
      path = "#{@key || "$root"}##{function.name}"
      return write_async_export(signature, outside, receiver, path) if function.async?
      abi = @layouts.signature(function, :lift, async: false)
      write_entry(path, abi.core_type) do
        @definitions.line("_call = Awsm::Bindings::Call.new")
        write_body(signature, outside, receiver, abi)
      end
      return unless abi.spill_result?
      @definitions.definition("fun #{@symbols.next} = #{"cabi_post_#{path}".inspect}(p0 : Int32)") { @definitions.line("Awsm::Bindings::Call.finish") }
    end

    # Writes an exported entry function at *path* with core signature *type*.
    # The body is placed in a `NoInline` helper so `Runtime.enter` can re-enter
    # it after an interruption.
    private def write_entry(path : String, type : ::Awsm::Types::FuncType, & : ->) : Nil
      name = @symbols.next
      signature = Library.signature(type)
      @definitions.line("@[NoInline]")
      @definitions.definition("def #{name}_body#{signature}#{" : Nil" if type.results.empty?}") { yield }
      args = "(#{type.params.map_with_index { |_, i| "p#{i}" }.join(", ")})" unless type.params.empty?
      @definitions.definition("fun #{name} = #{path.inspect}#{signature}") do
        @definitions.line("Awsm::Bindings::Runtime.enter { #{name}_body#{args} }")
      end
    end

    # Writes the `[async-lift]` entry function and its `[callback]` resumption
    # function at *path* for *signature* referenced from *outside* on *receiver*.
    private def write_async_export(signature : Signature, outside : Scope, receiver : String?, path : String) : Nil
      abi = @layouts.signature(signature.function, :lift, async: true)
      path = "[async-lift]#{path}"
      @definitions.definition("fun #{@symbols.next} = #{path.inspect}#{Library.signature(abi.core_type)}") do
        @definitions.block("Awsm::Bindings::Task.start do |_task|") do
          @definitions.line("_call = Awsm::Bindings::Call.new")
          write_body(signature, outside, receiver, abi)
        end
      end
      @definitions.definition("fun #{@symbols.next} = #{"[callback]#{path}".inspect}#{Library.signature(CoreTypes::CALLBACK)}") do
        @definitions.line("Awsm::Bindings::Task.resume(p0, p1, p2)")
      end
    end

    # Emits the body of an exported function for *signature* using *abi*,
    # lifting arguments from *outside*, invoking *receiver*, and lowering or
    # returning the result.
    private def write_body(signature : Signature, outside : Scope, receiver : String?, abi : Component::Abi::Signature) : Nil
      function = signature.function
      types = types(outside)
      values = GuestValues.new(types, @definitions)
      params = function.params.map(&.type)
      args = if abi.spill_params?
               values.receive_from_memory(params, "p0")
             else
               values.receive(params, Array.new(abi.core_type.params.size) { |i| "p#{i}" })
             end
      receiver ||= args.shift
      call = "#{receiver}.#{signature.name}#{"(#{args.join(", ")})" unless args.empty?}"
      result = function.result
      @definitions.line(result ? "_result = #{call}" : call)
      @definitions.line("_call.return_borrowed")
      return write_return(function, values, outside) if function.async?
      if result && abi.spill_result?
        address = values.give_in_memory([{result, "_result"}])
        write_settle
        @definitions.line("_call.keep")
        @definitions.line(address)
      else
        returned = values.give([{result, "_result"}]) if result
        @definitions.line("_value = #{returned[0]}") if returned
        write_settle
        @definitions.line("_call.free")
        @definitions.line("_value") if returned
      end
    end

    # Streams and futures that were passed on have to get going.
    private def write_settle : Nil
      @definitions.line("Awsm::Bindings::Task.settle") unless @endpoints.empty?
    end

    # Emits the `[task-return]` call for an asynchronous *function* using
    # *values* from *outside*, passing the result as flat values or in memory.
    private def write_return(function : WIT::Function, values : GuestValues, outside : Scope) : Nil
      result = function.result
      args = [] of String
      params = [] of ::Awsm::Types::ValueType
      if result
        if flat = @layouts.layout(result).flat
          params = flat
          args = values.give([{result, "_result"}])
        else
          params = [::Awsm::Types::ValueType::I32]
          args = [values.give_in_memory([{result, "_result"}])]
        end
      end
      type = ::Awsm::Types::FuncType.new(params, [] of ::Awsm::Types::ValueType)
      core = @library.function("[task-return]#{function.name}", type, outside)
      @definitions.line("_task.enter")
      @definitions.line(args.empty? ? core : "#{core}(#{args.join(", ")})")
      @definitions.line("_call.free")
    end
  end

  # :nodoc:
  # Names for functions at the top level, where those of all modules are.
  class Symbols
    @count = 0

    # Creates a symbol allocator prefixed for *module_name*.
    def initialize(module_name : String)
      @prefix = "__awsm_#{Names.method(module_name.underscore)}"
    end

    # Returns the next unique top-level function name.
    def next : String
      "#{@prefix}_#{(@count += 1) - 1}"
    end

    # Returns the top-level function name used to emit world metadata.
    def metadata : String
      "#{@prefix}_world"
    end
  end
end
