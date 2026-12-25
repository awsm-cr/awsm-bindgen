module Awsm::Bindgen
  # :nodoc:
  # Writes the types of a unit.
  class Definitions
    def initialize(@plan : Plan, @unit : Unit, @output : Output)
    end

    # Writes all types but resources, which depend on who implements them.
    def write : Nil
      @unit.types.each_value do |type|
        definition = type.definition
        case definition
        in WIT::Type         then write_alias(type, definition)
        in WIT::RecordType   then write_record(type, definition)
        in WIT::VariantType  then write_variant(type, definition.cases)
        in WIT::UnionType    then write_variant(type, definition.cases.map { |item| WIT::Case.new(item.name, item.type, item.docs) })
        in WIT::EnumType     then write_enum(type, definition.cases)
        in WIT::FlagsType    then write_flags(type, definition.flags)
        in WIT::ResourceType then next
        end
      end
    end

    private def types(scope : Scope) : Types
      Types.new(@plan, @unit, scope)
    end

    private def write_alias(type, definition : WIT::Type) : Nil
      @output.docs(type.metadata)
      @output.line("alias #{@unit.scope(type).name} = #{types(@unit.scope).crystal(definition)}")
      @output.gap
    end

    private def write_record(type, record : WIT::RecordType) : Nil
      scope = @unit.scope(type)
      types = types(scope)
      names = Names.new(Names::METHODS)
      fields = record.fields.map { |field| {names.allocate(Names.method(field.name)), field} }
      @output.docs(type.metadata)
      @output.definition("struct #{scope.name}") do
        @output.line("private FIELDS = #{strings(record.fields.map(&.name))}")
        @output.gap
        fields.each do |name, field|
          @output.docs(field.docs)
          @output.line("getter #{name} : #{types.crystal(field.type)}")
        end
        @output.gap
        @output.definition("def initialize(#{fields.join(", ") { |name, field| "@#{name} : #{types.crystal(field.type)}" }})") { }
        lift(types, "self") do
          items = record.fields.map_with_index { |field, i| types.lift(field.type, "_fields[#{i}]") }
          @output.line("#{types.bindings("Codec.fields")}(value) { |_fields| new(#{items.join(", ")}) }")
        end
        lower(types, "self") do
          items = fields.map { |name, field| types.lower(field.type, "value.#{name}") }
          @output.line("#{types.runtime("Values::Record")}.new(FIELDS, #{types.values(items)})")
        end
      end
    end

    # Writes a struct that holds one of several others, one for each case. Unlike
    # subclasses, these can be matched exhaustively.
    private def write_variant(type, cases : Array(WIT::Case)) : Nil
      scope = @unit.scope(type)
      types = types(scope)
      cases = cases.map { |item| {scope.nested(item.name), item} }
      @output.docs(type.metadata)
      @output.definition("struct #{scope.name}") do
        cases.each { |case_scope, item| write_case(case_scope, item) }
        @output.line("alias Kind = #{cases.join(" | ", &.[0].name)}")
        @output.gap
        @output.comment("Which case it is, to be matched with `in`.")
        @output.line("getter kind : Kind")
        @output.gap
        @output.definition("def initialize(@kind : Kind)") { }
        write_factories(types, cases)
        lift(types, "self") { lift_variant(types, cases) }
        lower(types, "self") { lower_variant(types, cases) }
      end
    end

    private def write_case(scope : Scope, item : WIT::Case) : Nil
      @output.docs(item.docs)
      @output.definition("struct #{scope.name}") do
        next unless type = item.type
        crystal = types(scope).crystal(type)
        @output.line("getter value : #{crystal}")
        @output.gap
        @output.block("def initialize(@value : #{crystal})") { }
      end
    end

    # Writes a method for each case that makes a value of the variant.
    private def write_factories(types : Types, cases : Array({Scope, WIT::Case})) : Nil
      names = Names.new(Names::METHODS + %w(lift lower name new))
      cases.each do |scope, item|
        name = names.allocate(Names.method(item.name))
        if type = item.type
          @output.definition("def self.#{name}(value : #{types.crystal(type)}) : self") { @output.line("new(#{scope.name}.new(value))") }
        else
          @output.definition("def self.#{name} : self") { @output.line("new(#{scope.name}.new)") }
        end
      end
    end

    private def lift_variant(types : Types, cases : Array({Scope, WIT::Case})) : Nil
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

    private def lower_variant(types : Types, cases : Array({Scope, WIT::Case})) : Nil
      @output.line("case kind = value.kind")
      @output.table(cases.map do |scope, item|
        payload = item.type.try { |type| ", #{types.lower(type, "kind.value")}" }
        {"in #{scope.name}", "then #{types.runtime("Values::Variant")}.new(#{item.name.inspect}#{payload})"}
      end)
      @output.line("end")
    end

    private def write_enum(type, labels : Array(WIT::Label)) : Nil
      write_labels(type, labels, "enum") { "" }
    end

    private def write_flags(type, labels : Array(WIT::Label)) : Nil
      write_labels(type, labels, "flags") { |index| (1_u32 << index).to_s }
    end

    # The labels are a constant next to the type, since constants of an enum are
    # its members.
    private def write_labels(type, labels : Array(WIT::Label), codec : String, & : Int32 -> String) : Nil
      scope = @unit.scope(type)
      types = types(scope)
      constant = "#{Names.method(scope.name.underscore).upcase}_LABELS"
      @output.line("private #{constant} = #{strings(labels.map(&.name))}")
      @output.gap
      @output.docs(type.metadata)
      flags = " : #{types.external("UInt32")}" if type.definition.is_a?(WIT::FlagsType)
      @output.line("@[Flags]") if flags
      @output.definition("enum #{scope.name}#{flags}") do
        labels.map_with_index { |label, i| {label, scope.constant(label.name), yield i} }
          .slice_when { |_, (label, _, _)| !label.docs.nil? }
          .each { |group| write_members(group) }
        @output.gap
        lift(types, "self") { @output.line("#{types.bindings("Codec.#{codec}")}(value, self, #{constant})") }
        lower(types, "self") { @output.line("#{types.bindings("Codec.lower_#{codec}")}(value, #{constant})") }
      end
    end

    # Writes members of which only the first one has documentation.
    private def write_members(members : Array({WIT::Label, String, String})) : Nil
      @output.docs(members[0][0].docs)
      width = members.max_of(&.[2].size)
      @output.table(members.map { |_, name, value| {name, value.empty? ? "" : "= #{value.rjust(width)}"} })
    end

    private def lift(types : Types, result : String, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def self.lift(value : #{types.runtime("Value")}?, context : #{types.bindings("Context")}) : #{result}") { yield }
    end

    private def lower(types : Types, type : String, & : ->) : Nil
      @output.line("# :nodoc:")
      @output.definition("def self.lower(value : #{type}, context : #{types.bindings("Context")}) : #{types.runtime("Value")}") { yield }
    end

    private def strings(items : Array(String)) : String
      "[#{items.join(", ", &.inspect)}]"
    end
  end
end
