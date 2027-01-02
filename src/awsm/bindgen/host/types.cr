module Awsm::Bindgen
  # :nodoc:
  # Types as a host uses them, with conversions from and to values of the runtime.
  class HostTypes < Types
    # Shorthand for `Component::AST::Primitive`.
    private alias Primitive = Component::AST::Primitive

    # Creates a host type resolver for *plan*, *unit*, and *scope*.
    # *context* is an expression for the `Bindings::Context` at the call site.
    def initialize(plan : Plan, unit : Unit, scope : Scope, @context : String = "context")
      super(plan, unit, scope)
    end

    # Returns a `HostTypes` in the same scope and context for types defined in
    # another *unit*.
    private def within(unit : Unit) : HostTypes
      unit == @unit ? self : HostTypes.new(@plan, unit, @scope, @context)
    end

    # Returns a fully-qualified reference to *name* under `Awsm::Component`.
    def runtime(name : String) : String
      external("Awsm::Component::#{name}")
    end

    # Returns the Crystal type name used for WIT `error-context` values on the
    # host (`Awsm::Component::ErrorContext`).
    def error_context : String
      runtime("ErrorContext")
    end

    # Converts runtime *value* of WIT *type* into its Crystal representation.
    # *depth* disambiguates block variables in nested conversions.
    def lift(type : WIT::Type, value : String, depth : Int32 = 1) : String
      @plan.count_type
      item = "_v#{depth}"
      case type
      in Primitive    then "#{value}.as(#{primitive(type)})"
      in WIT::TypeDef then lift_named(type, value, depth)
      in WIT::ListType
        return "#{value}.as(#{external("Bytes")})" if bytes?(type)
        "#{codec("list")}(#{value}, #{crystal(type)}) { |#{item}| #{lift(type.element, item, depth + 1)} }"
      in WIT::MapType
        "#{codec("map")}(#{value}, #{crystal(type)}) { |_k#{depth}, #{item}| {#{lift(type.key, "_k#{depth}")}, #{lift(type.value, item, depth + 1)}} }"
      in WIT::OptionType
        payload = lift(type.payload, item, depth + 1)
        payload = "#{bindings("Some")}(#{crystal(type.payload)}).new(#{payload})" if nilable?(type.payload)
        "#{codec("option")}(#{value}) { |#{item}| #{payload} }"
      in WIT::ResultType
        "#{codec("result")}(#{value}) { |_ok#{depth}, #{item}| _ok#{depth} ? #{lift_case("Ok", type.ok, item, depth)} : #{lift_case("Err", type.error, item, depth)} }"
      in WIT::TupleType
        items = type.types.map_with_index { |part, i| lift(part, "#{item}[#{i}]", depth + 1) }
        "#{codec("fields")}(#{value}) { |#{items.empty? ? "_" : item}| #{crystal(type)}.new(#{items.join(", ")}) }"
      in WIT::StreamType, WIT::FutureType
        element = type.element
        "#{crystal(type)}.lift(#{value}) { |#{element ? item : "_"}| #{element ? lift(element, item, depth + 1) : "nil"} }"
      in WIT::OwnType    then lift_handle(type.resource, value, "take")
      in WIT::BorrowType then lift_handle(type.resource, value, "get")
      end
    end

    # Emits a `Bindings::Ok` or `Bindings::Err` wrapper expression named *name*
    # lifting *value* of optional *type* at nesting *depth*.
    private def lift_case(name : String, type : WIT::Type?, value : String, depth : Int32) : String
      "#{bindings(name)}(#{crystal(type)}).new(#{type ? lift(type, value, depth + 1) : "nil"})"
    end

    # Lifts a named *type* from runtime *value* at nesting *depth*.
    private def lift_named(type : WIT::TypeDef, value : String, depth : Int32) : String
      original, unit = @plan.original(type, @unit)
      definition = original.definition
      # Other names for unnamed types have no methods.
      return within(unit).lift(definition, value, depth) if definition.is_a?(WIT::Type)
      "#{name(type)}.lift(#{value}, #{@context})"
    end

    # Lifts a resource handle *value* for *resource* using host *method*
    # (`"take"` or `"get"`), or wraps it as a guest resource or external handle.
    private def lift_handle(resource : WIT::TypeDef, value : String, method : String) : String
      return "#{value}.as(#{runtime("Resource")})" if external?(resource)
      return "#{name(resource)}::TYPE.#{method}(#{value})" unless exported?(resource)
      "#{name(resource)}.new(#{value}.as(#{runtime("Resource")}), #{@context})"
    end

    # Converts a Crystal expression *value* of WIT *type* to a runtime value.
    # *depth* disambiguates block variables in nested conversions.
    def lower(type : WIT::Type, value : String, depth : Int32 = 1) : String
      @plan.count_type
      item = "_v#{depth}"
      case type
      in Primitive    then value
      in WIT::TypeDef then lower_named(type, value, depth)
      in WIT::ListType
        value = "#{codec("fixed")}(#{value}, #{type.length})" if type.length
        return value if bytes?(type)
        "#{codec("lower_list")}(#{value}) { |#{item}| #{lower(type.element, item, depth + 1)} }"
      in WIT::MapType
        "#{codec("lower_map")}(#{value}) { |_k#{depth}, #{item}| {_k#{depth}, #{lower(type.value, item, depth + 1)}} }"
      in WIT::OptionType
        payload = nilable?(type.payload) ? "#{item}.value" : item
        "#{codec("lower_option")}(#{value}) { |#{item}| #{lower(type.payload, payload, depth + 1)} }"
      in WIT::ResultType
        ok = type.ok.try { |part| lower(part, "#{item}.value", depth + 1) } || "nil"
        error = type.error.try { |part| lower(part, "#{item}.error", depth + 1) } || "nil"
        "#{codec("lower_result")}(#{value}) { |#{item}| #{item}.is_a?(#{bindings("Ok")}) ? #{ok} : #{error} }"
      in WIT::TupleType
        items = type.types.map_with_index { |part, i| lower(part, "#{item}[#{i}]", depth + 1) }
        "#{codec("lower_tuple")}(#{value}) { |#{items.empty? ? "_" : item}| #{values(items)} }"
      in WIT::StreamType, WIT::FutureType
        element = type.element
        "#{value}.lower(#{@context}) { |#{element ? item : "_"}| #{element ? lower(element, item, depth + 1) : "#{runtime("V")}.tuple"}.as(#{runtime("Value")}) }"
      in WIT::OwnType    then lower_handle(type.resource, value, "own")
      in WIT::BorrowType then lower_handle(type.resource, value, "borrow")
      end
    end

    # Reads a Crystal value of WIT *type* from a `DirectValue` expression
    # *value*. *depth* disambiguates block variables in nested reads.
    def read(type : WIT::Type, value : String, depth : Int32 = 1) : String
      @plan.count_type
      item = "_v#{depth}"
      case type
      in Primitive then "#{value}.read(#{primitive(type)})"
      in WIT::TypeDef
        definition, unit = direct_definition(type)
        definition.is_a?(WIT::Type) ? within(unit).read(definition, value, depth) : "#{name(type)}.lift(#{value})"
      in WIT::ListType
        return "#{value}.read(#{external("Bytes")})" if bytes?(type)
        "#{codec("read_list")}(#{value}, #{crystal(type)}) { |#{item}| #{read(type.element, item, depth + 1)} }"
      in WIT::MapType
        "#{codec("read_map")}(#{value}, #{crystal(type)}) { |#{item}| {#{read(type.key, "#{item}[0]", depth + 1)}, #{read(type.value, "#{item}[1]", depth + 1)}} }"
      in WIT::OptionType
        payload = read(type.payload, item, depth + 1)
        payload = "#{bindings("Some")}(#{crystal(type.payload)}).new(#{payload})" if nilable?(type.payload)
        "#{value}.payload?.try { |#{item}| #{payload} }"
      in WIT::ResultType
        "#{value}.try { |#{item}| #{item}.case_index == 0 ? #{read_case("Ok", type.ok, item, depth)} : #{read_case("Err", type.error, item, depth)} }"
      in WIT::TupleType
        items = type.types.map_with_index { |part, i| read(part, "#{item}[#{i}]", depth + 1) }
        "#{value}.try { |#{items.empty? ? "_" : item}| #{crystal(type)}.new(#{items.join(", ")}) }"
      in WIT::StreamType, WIT::FutureType, WIT::OwnType, WIT::BorrowType then raise "BUG: handles cannot be read directly"
      end
    end

    # Emits a `Bindings::Ok` or `Bindings::Err` wrapper expression named *name*
    # reading *value* of optional *type* at nesting *depth*.
    private def read_case(name : String, type : WIT::Type?, value : String, depth : Int32) : String
      "#{bindings(name)}(#{crystal(type)}).new(#{type ? read(type, "#{value}.payload", depth + 1) : "nil"})"
    end

    # Writes a Crystal expression *value* of WIT *type* into a `DirectValue`
    # *target*. *depth* disambiguates block variables in nested writes.
    def write(type : WIT::Type, value : String, target : String, depth : Int32 = 1) : String
      @plan.count_type
      item, place = "_v#{depth}", "_t#{depth}"
      case type
      in Primitive then "#{target}.write(#{value})"
      in WIT::TypeDef
        definition, unit = direct_definition(type)
        definition.is_a?(WIT::Type) ? within(unit).write(definition, value, target, depth) : "#{name(type)}.lower(#{value}, #{target})"
      in WIT::ListType
        return "#{target}.write(#{value})" if bytes?(type)
        size = ", #{type.length}" if type.length
        "#{codec("write_list")}(#{value}, #{target}#{size}) { |#{item}, #{place}| #{write(type.element, item, place, depth + 1)} }"
      in WIT::MapType
        key = write(type.key, "_k#{depth}", "#{place}[0]", depth + 1)
        "#{codec("write_map")}(#{value}, #{target}) { |_k#{depth}, #{item}, #{place}| #{key}; #{write(type.value, item, "#{place}[1]", depth + 1)} }"
      in WIT::OptionType
        payload = nilable?(type.payload) ? "#{item}.value" : item
        "#{codec("write_option")}(#{value}, #{target}) { |#{item}, #{place}| #{write(type.payload, payload, place, depth + 1)} }"
      in WIT::ResultType
        ok = type.ok.try { |part| write(part, "#{item}.value", "#{place}.payload", depth + 1) } || "nil"
        error = type.error.try { |part| write(part, "#{item}.error", "#{place}.payload", depth + 1) } || "nil"
        place = "_" unless type.ok || type.error
        "#{codec("write_result")}(#{value}, #{target}) { |#{item}, #{place}| #{item}.is_a?(#{bindings("Ok")}) ? #{ok} : #{error} }"
      in WIT::TupleType
        items = type.types.map_with_index { |part, i| write(part, "#{item}[#{i}]", "#{place}[#{i}]", depth + 1) }
        "#{codec("write_tuple")}(#{value}, #{target}) { |#{item}, #{place}| #{items.join("; ")} }"
      in WIT::StreamType, WIT::FutureType, WIT::OwnType, WIT::BorrowType then raise "BUG: handles cannot be written directly"
      end
    end

    # Resolves the underlying definition and owning unit for *type*.
    private def direct_definition(type : WIT::TypeDef) : {WIT::Definition, Unit}
      original, unit = @plan.original(type, @unit)
      {original.definition, unit}
    end

    # Formats *items* as a typed `Array(Awsm::Component::Value)` literal.
    def values(items : Array(String)) : String
      "[#{items.join(", ")}] of #{runtime("Value")}"
    end

    # Lowers a named *type* from Crystal expression *value* at nesting *depth*.
    private def lower_named(type : WIT::TypeDef, value : String, depth : Int32) : String
      original, unit = @plan.original(type, @unit)
      definition = original.definition
      return within(unit).lower(definition, value, depth) if definition.is_a?(WIT::Type)
      "#{name(type)}.lower(#{value}, #{@context})"
    end

    # Lowers a resource handle *value* for *resource* using host *method*
    # (`"own"` or `"borrow"`), or extracts the handle from a guest/external
    # resource.
    private def lower_handle(resource : WIT::TypeDef, value : String, method : String) : String
      return method == "borrow" ? "#{value}.borrow" : value if external?(resource)
      exported?(resource) ? "#{value}.handle" : "#{name(resource)}::TYPE.#{method}(#{value})"
    end

    # Returns a qualified reference to `Bindings::Codec.*method*`.
    private def codec(method : String) : String
      bindings("Codec.#{method}")
    end
  end
end
