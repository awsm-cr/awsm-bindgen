module Awsm::Bindgen
  # :nodoc:
  # The types of streams and futures in a world.
  #
  # The builtins for a type are named after a function that has it as part of its
  # own type. Any will do, since these types are compared by what they consist of.
  class Endpoints
    # Union of WIT stream and future endpoint types.
    private alias Type = WIT::StreamType | WIT::FutureType
    # Shorthand for core WebAssembly value types.
    private alias Core = ::Awsm::Types::ValueType
    # Shorthand for core WebAssembly function types.
    private alias CoreType = ::Awsm::Types::FuncType

    # Name of the generated module holding endpoint builtin wrappers.
    NAME = "Endpoints"

    # Metadata for a single deduplicated stream or future endpoint type.
    # *position* is the index among the streams and futures of *function*.
    private record Item, type : Type, unit : Unit, constant : String, module_name : String, function : WIT::Function, position : Int32

    @items = {} of String => Item

    # Collects all stream and future endpoint types referenced across *plan*
    # using *layouts* for element sizing.
    def initialize(@plan : Plan, @layouts : Layouts)
      # Names from outside of all modules identify a type.
      @outside = Scope.new("")
      @scope = @plan.root.reserved(NAME)
      ([@plan.main] + @plan.imports).each { |unit| add(unit, unit.functions, unit.key || "$root") }
      @plan.exports.each { |unit| add(unit, unit.functions, "[export]#{unit.key}") }
      add(@plan.main, @plan.functions, "[export]$root")
    end

    # Returns whether the world uses no streams or futures.
    def empty? : Bool
      @items.empty?
    end

    # Scans *functions* in *unit* (imported or exported under *module_name*) and
    # records each distinct stream or future endpoint type.
    private def add(unit : Unit, functions : Array(WIT::Function), module_name : String) : Nil
      functions.each do |function|
        position = -1
        function.each_type do |type|
          each(type, unit) do |endpoint, owner|
            position += 1
            name = endpoint.is_a?(WIT::StreamType) ? "Stream" : "Future"
            @items[key(endpoint, owner)] ||= Item.new(endpoint, owner, "#{name}#{@items.size}", module_name, function, position)
          end
        end
      end
    end

    # Yields the streams and futures in *type* along with the *unit* in which
    # names have a meaning, in the order in which builtins count them.
    private def each(type : WIT::Type, unit : Unit, &block : Type, Unit ->) : Nil
      @plan.count_type
      return if type.is_a?(WIT::OwnType | WIT::BorrowType)
      if type.is_a?(WIT::TypeDef)
        unit = @plan.owner(type, unit)
        definition = type.definition
        # The type itself can be a stream or future.
        return each(definition, unit, &block) if definition.is_a?(WIT::Type)
        WIT::TypeWalk.each_part(definition) { |part| each(part, unit, &block) }
      else
        WIT::TypeWalk.each_part(type) { |part| each(part, unit, &block) }
        block.call(type, unit) if type.is_a?(Type)
      end
    end

    # Returns the deduplication key for endpoint *type* resolved within *unit*.
    private def key(type : Type, unit : Unit) : String
      types(unit, @outside).crystal(type)
    end

    # Returns a `GuestTypes` resolver for *unit* in *scope*.
    private def types(unit : Unit, scope : Scope) : GuestTypes
      GuestTypes.new(@plan, unit, scope, @layouts, self, "call")
    end

    # Returns the constant path for the endpoint wrapper of *type* using *types*
    # as seen from *scope*, or `nil` if no function uses *type*.
    def reference(type : Type, types : GuestTypes, scope : Scope) : String?
      item = @items[types.from(@outside).crystal(type)]? || return
      "#{scope.reference(@plan.root, NAME)}::#{item.constant.upcase}"
    end

    # Emits the `Endpoints` module containing a wrapper class and singleton
    # constant for each collected stream or future type into *output*.
    def write(output : Output) : Nil
      return if empty?
      output.line("# :nodoc:")
      output.definition("module #{NAME}") do
        @items.each_value { |item| write_item(item, output) }
        output.table(@items.values.map { |item| {item.constant.upcase, "= #{item.constant}.new"} })
      end
    end

    # Emits the `Bindings::Endpoint` subclass and its builtin `lib` for *item*
    # into *output*.
    private def write_item(item : Item, output : Output) : Nil
      scope = Scope.new(item.constant, @scope, ["Builtins"])
      types = types(item.unit, scope)
      library = Library.new(scope, "Builtins", item.module_name)
      element = item.type.element
      size = element ? @layouts.layout(element).size : 0
      crystal = types.crystal(element)
      address = "#{types.external("Pointer")}(#{types.external("UInt8")})"
      int = types.external("Int32")
      none = types.external("Nil")
      output.definition("class #{item.constant} < #{types.bindings("Endpoint")}(#{crystal})") do
        output.definition("def new_ends : #{types.external("Int64")}") { output.line(call(item, library, scope, "new", Array(Core).new, Core::I64)) }
        {"read" => "to", "write" => "from"}.each do |operation, parameter|
          output.definition("def #{operation}(handle : #{int}, #{parameter} : #{address}, count : #{int}) : #{int}") do
            args = ["handle", "#{types.memory("address")}(#{parameter})"]
            args << "count" if item.type.is_a?(WIT::StreamType)
            output.line(call(item, library, scope, operation, [Core::I32] * args.size, Core::I32, args))
          end
        end
        {"readable", "writable"}.each do |ending|
          output.definition("def drop_#{ending}(handle : #{int}) : #{none}") do
            output.line(call(item, library, scope, "drop-#{ending}", [Core::I32], nil, ["handle"]))
          end
        end
        output.definition("def size : #{int}") { output.line(size.to_s) }
        output.definition("def load(from : #{address}, call : #{types.bindings("Call")}) : #{crystal}") do
          output.line(element ? types.load(element, "from") : "nil")
        end
        output.definition("def store(value : #{crystal}, to : #{address}, call : #{types.bindings("Call")}) : #{none}") do
          output.line(element ? types.store(element, "value", "to") : "nil")
        end
        library.write(output)
      end
    end

    # Registers and returns a call expression for the canonical *operation*
    # builtin of *item* in *library* from *scope*, with core *params*, optional
    # *result*, and call *args*.
    private def call(item : Item, library : Library, scope : Scope, operation : String, params : Array(Core), result : Core?, args = [] of String) : String
      kind = item.type.is_a?(WIT::StreamType) ? "stream" : "future"
      # Reading and writing must not block, since the task may have more to do.
      prefix = "[async-lower]" if operation.in?("read", "write")
      name = "#{prefix}[#{kind}-#{operation}-#{item.position}]#{item.function.name}"
      function = library.function(name, CoreType.new(params, result ? [result] : [] of Core), scope)
      args.empty? ? function : "#{function}(#{args.join(", ")})"
    end
  end
end
