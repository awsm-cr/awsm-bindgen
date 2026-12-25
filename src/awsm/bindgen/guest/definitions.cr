module Awsm::Bindgen
  # :nodoc:
  # The types of a unit for components, which know how they are in memory.
  class GuestDefinitions < Definitions
    def initialize(plan : Plan, unit : Unit, output : Output, @layouts : Layouts, @endpoints : Endpoints)
      super(plan, unit, output)
    end

    protected def types(scope : Scope) : GuestTypes
      GuestTypes.new(@plan, @unit, scope, @layouts, @endpoints, "call")
    end

    protected def variant_methods : Array(String)
      %w(load)
    end

    protected def write_names(scope : Scope, type : WIT::TypeDef) : Nil
    end

    protected def convert_record(scope : Scope, fields : Array({String, WIT::Field})) : Nil
      types = types(scope)
      offsets = @layouts.record(fields.map(&.[1].type)).offsets
      load(types) do
        items = fields.map_with_index { |(_, field), i| types.load(field.type, types.at("from", offsets[i])) }
        @output.line("new(#{items.join(", ")})")
      end
      store(types) do
        fields.each_with_index { |(name, field), i| @output.line(types.store(field.type, "@#{name}", types.at("to", offsets[i]))) }
      end
    end

    protected def convert_variant(scope : Scope, cases : Array({Scope, WIT::Case})) : Nil
      types = types(scope)
      layout = @layouts.variant(cases.map(&.[1]))
      discriminant = types.external("UInt#{layout.discriminant_size * 8}")
      suffix = "_u#{layout.discriminant_size * 8}"
      load(types) do
        @output.line("case #{types.memory("read")}(#{discriminant}, from)")
        width = (cases.size - 1).to_s.size
        rows = cases.map_with_index do |(case_scope, item), i|
          payload = item.type.try { |type| "(#{types.load(type, types.at("from", layout.payload_offset))})" }
          {"when #{i.to_s.rjust(width)}", "then new(#{case_scope.name}.new#{payload})"}
        end
        rows << {"else", "     raise \"invalid discriminant\""}
        @output.table(rows)
        @output.line("end")
      end
      store(types) do
        @output.line("case kind = @kind")
        cases.each_with_index do |(case_scope, item), i|
          @output.section("in #{case_scope.name}") do
            @output.line("#{types.memory("write")}(#{i}#{suffix}, to)")
            item.type.try { |type| @output.line(types.store(type, "kind.value", types.at("to", layout.payload_offset))) }
          end
        end
        @output.line("end")
      end
    end

    protected def convert_labels(scope : Scope, type : WIT::TypeDef, count : Int32) : Nil
      types = types(scope)
      bits = @layouts.layout(type).size * 8
      number = types.external("UInt#{bits}")
      load(types) do
        value = "#{types.memory("read")}(#{number}, from)"
        @output.line(type.definition.is_a?(WIT::FlagsType) ? "new(#{value}.to_u32!)" : "from_value(#{value})")
      end
      store(types) { @output.line("#{types.memory("write")}(value.to_u#{bits}!, to)") }
    end

    private def load(types : GuestTypes, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def self.load(#{address(types, "from")}) : self") { yield }
    end

    private def store(types : GuestTypes, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def store(#{address(types, "to")}) : #{types.external("Nil")}") { yield }
    end

    private def address(types : GuestTypes, name : String) : String
      "#{name} : #{types.external("Pointer")}(#{types.external("UInt8")}), call : #{types.bindings("Call")}"
    end
  end
end
