module Awsm::Bindgen
  # :nodoc:
  # Writes the types of a unit. What converts their values depends on the side.
  abstract class Definitions
    # Creates a type definition writer for *unit* using *plan* and emitting Crystal
    # code into *output*.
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

    # Returns a `Types` formatter for writing type expressions inside *scope*.
    protected abstract def types(scope : Scope) : Types

    # Writes the methods that convert a record in *scope*. *fields* pairs each
    # allocated Crystal getter name with its `WIT::Field`.
    protected abstract def convert_record(scope : Scope, fields : Array({String, WIT::Field})) : Nil

    # Writes the methods that convert a variant in *scope*, given its case scopes
    # and `WIT::Case` definitions in *cases*.
    protected abstract def convert_variant(scope : Scope, cases : Array({Scope, WIT::Case})) : Nil

    # Writes the methods that convert an enum or flags *type* in *scope* with
    # *count* members.
    protected abstract def convert_labels(scope : Scope, type : WIT::TypeDef, count : Int32) : Nil

    # Writes constants that a record, enum, or flags *type* needs in *scope*, if any.
    protected abstract def write_names(scope : Scope, type : WIT::TypeDef) : Nil

    # Returns method names reserved in variants besides standard object methods.
    protected abstract def variant_methods : Array(String)

    # Writes a Crystal `alias` for *type* pointing to *definition*.
    private def write_alias(type, definition : WIT::Type) : Nil
      @output.docs(type.metadata)
      @output.line("alias #{@unit.scope(type).name} = #{types(@unit.scope).crystal(definition)}")
      @output.gap
    end

    # Writes a Crystal `struct` for *type* with getters and an initializer for *record*.
    private def write_record(type, record : WIT::RecordType) : Nil
      scope = @unit.scope(type)
      types = types(scope)
      names = Names.new(Names::METHODS)
      fields = record.fields.map { |field| {names.allocate(Names.method(field.name)), field} }
      @output.docs(type.metadata)
      @output.definition("struct #{scope.name}") do
        write_names(scope, type)
        fields.each do |name, field|
          @output.docs(field.docs)
          @output.line("getter #{name} : #{types.crystal(field.type)}")
        end
        @output.gap
        @output.definition("def initialize(#{fields.join(", ") { |name, field| "@#{name} : #{types.crystal(field.type)}" }})") { }
        convert_record(scope, fields)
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
        convert_variant(scope, cases)
      end
    end

    # Writes the nested case struct for *item* inside *scope*.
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
      names = Names.new(Names::METHODS + variant_methods + %w(name new))
      cases.each do |scope, item|
        name = names.allocate(Names.method(item.name))
        if type = item.type
          @output.definition("def self.#{name}(value : #{types.crystal(type)}) : self") { @output.line("new(#{scope.name}.new(value))") }
        else
          @output.definition("def self.#{name} : self") { @output.line("new(#{scope.name}.new)") }
        end
      end
    end

    # Writes a Crystal `enum` for *type* from its WIT enum *labels*.
    private def write_enum(type, labels : Array(WIT::Label)) : Nil
      write_labels(type, labels) { "" }
    end

    # Writes a `@[Flags]` Crystal `enum` for *type* from its WIT flags *labels*.
    private def write_flags(type, labels : Array(WIT::Label)) : Nil
      write_labels(type, labels) { |index| (1_u32 << index).to_s }
    end

    # Writes a Crystal `enum` for *type* using *labels*, yielding each member's
    # zero-based index to compute its explicit value (or `""` for implicit values).
    private def write_labels(type, labels : Array(WIT::Label), & : Int32 -> String) : Nil
      scope = @unit.scope(type)
      types = types(scope)
      write_names(scope, type)
      @output.docs(type.metadata)
      flags = " : #{types.external("UInt32")}" if type.definition.is_a?(WIT::FlagsType)
      @output.line("@[#{types.external("Flags")}]") if flags
      @output.definition("enum #{scope.name}#{flags}") do
        labels.map_with_index { |label, i| {label, scope.constant(label.name), yield i} }
          .slice_when { |_, (label, _, _)| !label.docs.try(&.blank?).in?(nil, true) }
          .each { |group| write_members(group) }
        @output.gap
        convert_labels(scope, type, labels.size)
      end
    end

    # Writes members of which only the first one can have documentation.
    private def write_members(members : Array({WIT::Label, String, String})) : Nil
      @output.docs(members[0][0].docs)
      width = members.max_of(&.[2].size)
      @output.table(members.map { |_, name, value| {name, value.empty? ? "" : "= #{value.rjust(width)}"} })
    end
  end
end
