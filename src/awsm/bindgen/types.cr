module Awsm::Bindgen
  # :nodoc:
  # Writes types as Crystal expressions.
  abstract class Types
    # Shorthand for `Component::AST::Primitive`.
    private alias Primitive = Component::AST::Primitive

    # Creates a type formatter for *plan*. *unit* gives names in WIT their meaning,
    # and *scope* is where the Crystal type expressions are written.
    def initialize(@plan : Plan, @unit : Unit, @scope : Scope)
    end

    # A name from the runtime or the support library.
    def external(path : String) : String
      @scope.external(path)
    end

    # Returns a reference to *name* under `Awsm::Bindings`, prefixed with `::` if
    # shadowed in the current scope.
    def bindings(name : String) : String
      external("Awsm::Bindings::#{name}")
    end

    # The type for an `error-context`.
    abstract def error_context : String

    # The name of a type of this or another unit.
    def name(type : WIT::TypeDef) : String
      @scope.reference(@plan.owner(type, @unit).scope(type))
    end

    # The Crystal type for a WIT type; `Nil` for none.
    def crystal(type : WIT::Type?) : String
      @plan.count_type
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

    # Returns the Crystal type name for the WIT primitive *type*.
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
      in .error_context? then error_context
      end
    end

    # Returns the Crystal type expression for `option<payload>`, wrapping nested
    # options in `Awsm::Bindings::Some` to distinguish `some(none)` from `none`.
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

    # Returns `true` if *type* is a `list<u8>`, which maps to Crystal `Bytes`.
    private def bytes?(type : WIT::ListType) : Bool
      structure(type.element) == Primitive::U8
    end

    # Whether something else than the bindings implements the resource.
    protected def external?(resource : WIT::TypeDef) : Bool
      @plan.original(resource, @unit)[1].external?
    end

    # Whether the component implements the resource, rather than the host.
    protected def exported?(resource : WIT::TypeDef) : Bool
      @plan.original(resource, @unit)[1].exported?
    end
  end
end
