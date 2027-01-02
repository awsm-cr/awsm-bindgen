module Awsm::Bindgen
  # :nodoc:
  # Writes how a function passes values on and receives them: as core values, or
  # in memory if there are too many.
  class GuestValues
    # Shorthand for `Layouts::Layout`.
    private alias Layout = Layouts::Layout

    # Creates a value marshaler using *types* for the target scope and emitting
    # temporary statements into *output*.
    def initialize(@types : GuestTypes, @output : Output)
      @flat = Flat.new(@types)
      @variables = 0
    end

    # Returns the next unique temporary variable name (`_a0`, `_a1`, ...).
    private def variable : String
      "_a#{(@variables += 1) - 1}"
    end

    # Emits a temporary call-scoped allocation for *layout* and returns its
    # variable name.
    private def allocate(layout : Layout) : String
      name = variable
      @output.line("#{name} = _call.allocate(#{layout.size})")
      name
    end

    # Emits statements to lower *items* (`{type, expression}` pairs) and returns
    # the flattened core value expressions.
    def give(items : Array({WIT::Type, String})) : Array(String)
      items.flat_map do |type, value|
        @types.lower(type, value) || begin
          layout = @types.layouts.layout(type)
          memory = allocate(layout)
          @output.line(@types.store(type, value, memory))
          @flat.load(layout, memory)
        end
      end
    end

    # Like `#give`, but writes *items* contiguously into linear memory and
    # returns the resulting address expression.
    def give_in_memory(items : Array({WIT::Type, String})) : String
      layout = @types.layouts.record(items.map(&.[0]))
      memory = allocate(layout)
      items.each_with_index { |(type, value), i| @output.line(@types.store(type, value, @types.at(memory, layout.offsets[i]))) }
      "#{@types.memory("address")}(#{memory})"
    end

    # Emits statements to lift *types* from flattened core *values* and returns
    # Crystal expressions for each value.
    def receive(types : Array(WIT::Type), values : Array(String)) : Array(String)
      values = values.dup
      types.map do |type|
        layout = @types.layouts.layout(type)
        own = values.shift(layout.flat.not_nil!.size)
        @types.lift(type, own) || begin
          memory = allocate(layout)
          @flat.store(layout, memory, own, @output)
          @types.load(type, memory)
        end
      end
    end

    # Like `#receive`, reading *types* from component-owned linear memory at
    # *address* and freeing that buffer afterward.
    def receive_from_memory(types : Array(WIT::Type), address : String) : Array(String)
      layout = @types.layouts.record(types)
      memory = variable
      @output.line("#{memory} = #{@types.memory("pointer")}(#{address})")
      values = types.map_with_index do |type, i|
        name = variable
        @output.line("#{name} = #{@types.load(type, @types.at(memory, layout.offsets[i]))}")
        name
      end
      @output.line("#{@types.memory("free")}(#{memory})")
      values
    end

    # Allocates linear memory for a result of WIT *type* returned via out-pointer.
    # Returns `{address_expression, load_expression}`.
    def result_in_memory(type : WIT::Type) : {String, String}
      memory = allocate(@types.layouts.layout(type))
      {"#{@types.memory("address")}(#{memory})", @types.load(type, memory)}
    end
  end
end
