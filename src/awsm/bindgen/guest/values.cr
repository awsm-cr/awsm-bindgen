module Awsm::Bindgen
  # :nodoc:
  # Writes how a function passes values on and receives them: as core values, or
  # in memory if there are too many.
  class GuestValues
    private alias Layout = Layouts::Layout

    # `types` is for the place where the code is written.
    def initialize(@types : GuestTypes, @output : Output)
      @flat = Flat.new(@types)
      @variables = 0
    end

    private def variable : String
      "_a#{(@variables += 1) - 1}"
    end

    private def allocate(layout : Layout) : String
      name = variable
      @output.line("#{name} = _call.allocate(#{layout.size})")
      name
    end

    # Writes what is needed to pass on the values of expressions, and returns the
    # core values.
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

    # Like `#give`, but in memory. Returns the address.
    def give_in_memory(items : Array({WIT::Type, String})) : String
      layout = @types.layouts.record(items.map(&.[0]))
      memory = allocate(layout)
      items.each_with_index { |(type, value), i| @output.line(@types.store(type, value, @types.at(memory, layout.offsets[i]))) }
      "#{@types.memory("address")}(#{memory})"
    end

    # Writes what is needed to receive values, and returns expressions for them.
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

    # Like `#receive`, from memory that belongs to the component.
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

    # Writes the allocation of memory for a result that a function returns there.
    # Returns the address to pass, and the expression to read the result with.
    def result_in_memory(type : WIT::Type) : {String, String}
      memory = allocate(@types.layouts.layout(type))
      {"#{@types.memory("address")}(#{memory})", @types.load(type, memory)}
    end
  end
end
