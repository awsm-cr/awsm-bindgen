module Awsm::Bindgen
  # :nodoc:
  # Writes types and conversions as Crystal expressions.
  class Types
    private alias Primitive = Component::AST::Primitive

    # `unit` gives names in WIT their meaning, `scope` is where the expressions
    # are written, and `context` an expression for the `Bindings::Context` there.
    def initialize(@plan : Plan, @unit : Unit, @scope : Scope, @context : String = "context")
    end

    # The same place, for types that are written in another unit.
    private def within(unit : Unit) : Types
      unit == @unit ? self : Types.new(@plan, unit, @scope, @context)
    end

    # A name from the runtime or the support library.
    def external(path : String) : String
      @scope.external(path)
    end

    def bindings(name : String) : String
      external("Awsm::Bindings::#{name}")
    end

    def runtime(name : String) : String
      external("Awsm::Component::#{name}")
    end

    # The name of a type of this or another unit.
    def name(type : WIT::TypeDef) : String
      @scope.reference(@plan.owner(type, @unit).scope(type))
    end

    # The Crystal type for a WIT type; `Nil` for none.
    def crystal(type : WIT::Type?) : String
      case type
      in Nil             then external("Nil")
      in Primitive       then primitive(type)
      in WIT::TypeDef    then name(type)
      in WIT::ListType   then bytes?(type) ? external("Bytes") : "#{external("Array")}(#{crystal(type.element)})"
      in WIT::MapType    then "#{external("Hash")}(#{crystal(type.key)}, #{crystal(type.value)})"
      in WIT::OptionType then optional(type.payload)
      in WIT::ResultType then "#{bindings("Ok")}(#{crystal(type.ok)}) | #{bindings("Err")}(#{crystal(type.error)})"
      in WIT::TupleType  then "#{external("Tuple")}(#{type.types.join(", ") { |item| crystal(item) }})"
      in WIT::StreamType then "#{bindings("Stream")}(#{crystal(type.element)})"
      in WIT::FutureType then "#{bindings("Future")}(#{crystal(type.element)})"
      in WIT::OwnType    then name(type.resource)
      in WIT::BorrowType then name(type.resource)
      end
    end

    private def primitive(type : Primitive) : String
      case type
      in .bool?          then external("Bool")
      in .u8?            then external("UInt8")
      in .s8?            then external("Int8")
      in .u16?           then external("UInt16")
      in .s16?           then external("Int16")
      in .u32?           then external("UInt32")
      in .s32?           then external("Int32")
      in .u64?           then external("UInt64")
      in .s64?           then external("Int64")
      in .f32?           then external("Float32")
      in .f64?           then external("Float64")
      in .char?          then external("Char")
      in .string?        then external("String")
      in .error_context? then runtime("ErrorContext")
      end
    end

    private def optional(payload : WIT::Type) : String
      return "#{bindings("Some")}(#{crystal(payload)})?" if nilable?(payload)
      type = crystal(payload)
      payload.is_a?(WIT::ResultType) ? "(#{type})?" : "#{type}?"
    end

    # Follows names to the structure that they stand for.
    private def structure(type : WIT::Type) : WIT::Definition
      return type unless type.is_a?(WIT::TypeDef)
      type.original.definition
    end

    # Whether nil is a value of the Crystal type.
    private def nilable?(type : WIT::Type) : Bool
      structure(type).is_a?(WIT::OptionType)
    end

    private def bytes?(type : WIT::ListType) : Bool
      structure(type.element) == Primitive::U8
    end

    # Converts the runtime's value to the Crystal type. `depth` makes variables of
    # nested blocks differ.
    def lift(type : WIT::Type, value : String, depth : Int32 = 1) : String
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

    private def lift_case(name : String, type : WIT::Type?, value : String, depth : Int32) : String
      "#{bindings(name)}(#{crystal(type)}).new(#{type ? lift(type, value, depth + 1) : "nil"})"
    end

    private def lift_named(type : WIT::TypeDef, value : String, depth : Int32) : String
      original, unit = @plan.original(type, @unit)
      definition = original.definition
      # Other names for unnamed types have no methods.
      return within(unit).lift(definition, value, depth) if definition.is_a?(WIT::Type)
      "#{name(type)}.lift(#{value}, #{@context})"
    end

    private def lift_handle(resource : WIT::TypeDef, value : String, method : String) : String
      return "#{name(resource)}::TYPE.#{method}(#{value})" unless guest?(resource)
      "#{name(resource)}.new(#{value}.as(#{runtime("Resource")}), #{@context})"
    end

    # Converts an expression of the Crystal type to the runtime's value.
    def lower(type : WIT::Type, value : String, depth : Int32 = 1) : String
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

    # An array of values of the runtime.
    def values(items : Array(String)) : String
      "[#{items.join(", ")}] of #{runtime("Value")}"
    end

    private def lower_named(type : WIT::TypeDef, value : String, depth : Int32) : String
      original, unit = @plan.original(type, @unit)
      definition = original.definition
      return within(unit).lower(definition, value, depth) if definition.is_a?(WIT::Type)
      "#{name(type)}.lower(#{value}, #{@context})"
    end

    private def lower_handle(resource : WIT::TypeDef, value : String, method : String) : String
      guest?(resource) ? "#{value}.handle" : "#{name(resource)}::TYPE.#{method}(#{value})"
    end

    private def codec(method : String) : String
      bindings("Codec.#{method}")
    end

    # Whether the component implements the resource, rather than the host.
    private def guest?(resource : WIT::TypeDef) : Bool
      @plan.original(resource, @unit)[1].exported?
    end
  end
end
