module Awsm::Bindgen
  # :nodoc:
  # How the values of a world are in memory and passed as core values.
  class Layouts
    alias Layout = Component::Abi::Layout
    alias Core = ::Awsm::Types::ValueType

    private alias Types = Component::Types
    private alias Abi = Component::Abi

    @named = {} of WIT::TypeDef => Types::ValueType
    @types = {} of WIT::Type => Types::ValueType

    def initialize
      @compiler = Layout::Compiler.new(wide: false)
      @resource = Types::ResourceType.new
    end

    def layout(type : WIT::Definition) : Layout
      @compiler.compile(value(type))
    end

    # The layout of several values one after another.
    def record(types : Array(WIT::Type)) : Layout
      @compiler.compile_params(types.map { |type| value(type) })
    end

    # The layout of a variant with these cases.
    def variant(cases : Array(WIT::Case)) : Layout
      layout(WIT::VariantType.new(cases))
    end

    # How the core function for a function is called: one that is imported, or
    # one that is exported.
    def signature(function : WIT::Function, side : Abi::Signature::Side, async : Bool) : Abi::Signature
      params = function.params.map { |param| Types::Field.new(param.name, value(param.type)) }
      type = Types::FuncType.new(params, function.result.try { |result| value(result) }, function.async?)
      Abi::Signature.new(type, side, async, callback: true, wide: false, param_compiler: @compiler, result_compiler: @compiler)
    end

    private def value(type : WIT::Definition) : Types::ValueType
      case type
      when WIT::TypeDef then @named[type] ||= structure(type.definition)
      when WIT::Type    then @types[type] ||= structure(type)
      else                   structure(type)
      end
    end

    private def structure(definition : WIT::Definition) : Types::ValueType
      case definition
      in Component::AST::Primitive then Types.primitive(definition)
      in WIT::TypeDef              then value(definition)
      in WIT::ListType             then Types::ListType.new(value(definition.element), definition.length)
      in WIT::MapType              then Types::MapType.new(Types.primitive(definition.key), value(definition.value))
      in WIT::OptionType           then Types::OptionType.new(value(definition.payload))
      in WIT::ResultType           then Types::ResultType.new(optional(definition.ok), optional(definition.error))
      in WIT::TupleType            then Types::TupleType.new(definition.types.map { |type| value(type) })
      in WIT::StreamType           then Types::StreamType.new(optional(definition.element))
      in WIT::FutureType           then Types::FutureType.new(optional(definition.element))
      in WIT::OwnType              then Types::OwnType.new(@resource)
      in WIT::BorrowType           then Types::BorrowType.new(@resource)
      in WIT::ResourceType         then raise ArgumentError.new("resources are only used by handles")
      in WIT::RecordType           then Types::RecordType.new(definition.fields.map { |field| Types::Field.new(field.name, value(field.type)) })
      in WIT::UnionType            then Types::UnionType.new(definition.cases.map { |item| Types::Field.new(item.name, value(item.type)) })
      in WIT::VariantType          then Types::VariantType.new(definition.cases.map { |item| Types::Case.new(item.name, optional(item.type)) })
      in WIT::EnumType             then Types::EnumType.new(definition.cases.map(&.name))
      in WIT::FlagsType            then Types::FlagsType.new(definition.flags.map(&.name))
      end
    end

    private def optional(type : WIT::Type?) : Types::ValueType?
      type.try { |type| value(type) }
    end
  end
end
