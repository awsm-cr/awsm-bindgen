module Awsm::Bindgen
  # :nodoc:
  # The types of a unit for hosts, which exchange values with the runtime.
  class HostDefinitions < Definitions
    # Returns a `HostTypes` resolver scoped to *scope* within the current unit.
    protected def types(scope : Scope) : HostTypes
      HostTypes.new(@plan, @unit, scope)
    end

    # Returns method names reserved on generated variant types.
    protected def variant_methods : Array(String)
      %w(lift lower)
    end

    # Emits the WIT field or case name constants for *type* in *scope*.
    #
    # The labels of enums and flags are emitted as constants next to the type,
    # since constants inside an enum are its members.
    protected def write_names(scope : Scope, type : WIT::TypeDef) : Nil
      case definition = type.definition
      when WIT::RecordType then @output.line("private FIELDS = #{strings(definition.fields.map(&.name))}")
      when WIT::EnumType   then @output.line("private #{labels(scope)} = #{strings(definition.cases.map(&.name))}")
      when WIT::FlagsType  then @output.line("private #{labels(scope)} = #{strings(definition.flags.map(&.name))}")
      end
      @output.gap
    end

    # Returns the constant name for the WIT case/flag labels of *scope*.
    private def labels(scope : Scope) : String
      "#{Names.method(scope.name.underscore).upcase}_LABELS"
    end

    # Emits `lift` and `lower` conversion methods for a record in *scope* with
    # *fields*, plus direct-memory overloads when every field is direct.
    protected def convert_record(scope : Scope, fields : Array({String, WIT::Field})) : Nil
      types = types(scope)
      lift(types, "self") do
        items = fields.map_with_index { |(_, field), i| types.lift(field.type, "_fields[#{i}]") }
        @output.line("#{types.bindings("Codec.fields")}(value) { |_fields| new(#{items.join(", ")}) }")
      end
      lower(types, "self") do
        items = fields.map { |name, field| types.lower(field.type, "value.#{name}") }
        @output.line("#{types.runtime("Values::Record")}.new(FIELDS, #{types.values(items)})")
      end
      return unless fields.all? { |_, field| @plan.direct?(field.type) }
      read(types, "self") do
        @output.line("new(#{fields.map_with_index { |(_, field), i| types.read(field.type, "value[#{i}]") }.join(", ")})")
      end
      write(types, "self") do
        fields.each_with_index { |(name, field), i| @output.line(types.write(field.type, "value.#{name}", "target[#{i}]")) }
      end
    end

    # Emits `lift` and `lower` conversion methods for a variant in *scope* with
    # *cases*, plus direct-memory overloads when every case payload is direct.
    protected def convert_variant(scope : Scope, cases : Array({Scope, WIT::Case})) : Nil
      types = types(scope)
      lift(types, "self") { lift_variant(types, cases) }
      lower(types, "self") { lower_variant(types, cases) }
      return unless cases.all? { |_, item| @plan.direct?(item.type) }
      read(types, "self") { read_variant(types, cases) }
      write(types, "self") { write_variant(types, cases) }
    end

    # Emits the body of `.lift` for a variant with *cases* using *types*.
    private def lift_variant(types : HostTypes, cases : Array({Scope, WIT::Case})) : Nil
      @output.line("variant = value.as(#{types.runtime("Values::Variant")})")
      @output.line("payload = variant.payload") if cases.any?(&.[1].type)
      @output.line("case variant.name")
      rows = cases.map do |scope, item|
        payload = item.type.try { |type| "(#{types.lift(type, "payload")})" }
        {"when #{item.name.inspect}", "then new(#{scope.name}.new#{payload})"}
      end
      rows << {"else", "     raise #{types.runtime("ValueError")}.new(\"unknown case \#{variant.name}\")"}
      @output.table(rows)
      @output.line("end")
    end

    # Emits the body of `.lower` for a variant with *cases* using *types*.
    private def lower_variant(types : HostTypes, cases : Array({Scope, WIT::Case})) : Nil
      @output.line("case kind = value.kind")
      @output.table(cases.map do |scope, item|
        payload = item.type.try { |type| ", #{types.lower(type, "kind.value")}" }
        {"in #{scope.name}", "then #{types.runtime("Values::Variant")}.new(#{item.name.inspect}#{payload})"}
      end)
      @output.line("end")
    end

    # Emits the body of the direct-memory `.lift` overload for a variant with
    # *cases* using *types*.
    #
    # The runtime has checked the index, but the compiler does not know that.
    private def read_variant(types : HostTypes, cases : Array({Scope, WIT::Case})) : Nil
      rows = cases.map_with_index do |(scope, item), i|
        payload = item.type.try { |type| "(#{types.read(type, "value.payload")})" }
        "new(#{scope.name}.new#{payload})"
      end
      return @output.line(rows[0]) if rows.size == 1
      @output.line("case value.case_index")
      last = rows.size - 1
      # Numbers are aligned to the right.
      width = (last - 1).to_s.size
      rows.each_with_index do |row, i|
        @output.line(i == last ? "else#{" " * (width + 7)}#{row}" : "when #{i.to_s.rjust(width)} then #{row}")
      end
      @output.line("end")
    end

    # Emits the body of the direct-memory `.lower` overload for a variant with
    # *cases* using *types*.
    private def write_variant(types : HostTypes, cases : Array({Scope, WIT::Case})) : Nil
      @output.line("case kind = value.kind")
      cases.each_with_index do |(scope, item), i|
        @output.line("in #{scope.name}")
        @output.line("  target.write_case(#{i})")
        item.type.try { |type| @output.line("  #{types.write(type, "kind.value", "target.payload")}") }
      end
      @output.line("end")
    end

    # Emits `lift`, `lower`, and direct-memory conversion methods for an enum or
    # flags *type* in *scope* with *count* members.
    protected def convert_labels(scope : Scope, type : WIT::TypeDef, count : Int32) : Nil
      types = types(scope)
      codec = type.definition.is_a?(WIT::FlagsType) ? "flags" : "enum"
      lift(types, "self") { @output.line("#{types.bindings("Codec.#{codec}")}(value, self, #{labels(scope)})") }
      lower(types, "self") { @output.line("#{types.bindings("Codec.lower_#{codec}")}(value, #{labels(scope)})") }
      read(types, "self") { @output.line("#{types.bindings("Codec.read_#{codec}")}(value, self)") }
      write(types, "self") { @output.line("#{types.bindings("Codec.write_#{codec}")}(value, target, #{count})") }
    end

    # Emits a `self.lift(value, context)` method returning *result* using *types*,
    # yielding to emit its body.
    private def lift(types : HostTypes, result : String, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def self.lift(value : #{types.runtime("Value")}?, context : #{types.bindings("Context")}) : #{result}") { yield }
    end

    # Emits a `self.lower(value, context)` method taking *type* using *types*,
    # yielding to emit its body.
    private def lower(types : HostTypes, type : String, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def self.lower(value : #{type}, context : #{types.bindings("Context")}) : #{types.runtime("Value")}") { yield }
    end

    # Emits a direct-memory `self.lift(value)` overload returning *result* using
    # *types*, yielding to emit its body.
    private def read(types : HostTypes, result : String, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def self.lift(value : #{types.runtime("DirectValue")}) : #{result}") { yield }
    end

    # Emits a direct-memory `self.lower(value, target)` overload taking *type*
    # using *types*, yielding to emit its body.
    private def write(types : HostTypes, type : String, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def self.lower(value : #{type}, target : #{types.runtime("DirectValue")}) : #{types.external("Nil")}") { yield }
    end

    # Formats *items* as a Crystal `Array(String)` literal.
    private def strings(items : Array(String)) : String
      "[#{items.join(", ", &.inspect)}]"
    end
  end
end
