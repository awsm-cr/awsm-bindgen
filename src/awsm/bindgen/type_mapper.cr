require "awsm-wit"
require "./naming"

module Awsm::Bindgen
  # Maps WIT AST types (`Awsm::Component::WIT::AST::Type`) to Crystal type
  # annotations and `ComponentValue` encode/decode expressions.
  #
  # Supports resolving local WIT `type` aliases so that aliased primitives,
  # lists, options, results, and tuples generate valid `ComponentValue` codecs.
  #
  # ```
  # mapper = Awsm::Bindgen::TypeMapper.new
  # mapper.map_type(Awsm::Component::WIT::AST::PrimitiveType::String) # => "String"
  # mapper.map_type(
  #   Awsm::Component::WIT::AST::ListType.new(Awsm::Component::WIT::AST::PrimitiveType::U8)
  # ) # => "Bytes"
  # ```
  class TypeMapper
    # :nodoc:
    alias AST = Awsm::Component::WIT::AST

    # Creates a new `TypeMapper` with an optional map of WIT type-alias names
    # to their underlying `AST::Type` definitions.
    #
    # ```
    # aliases = {"user-id" => Awsm::Component::WIT::AST::PrimitiveType::U64.as(Awsm::Component::WIT::AST::Type)}
    # mapper = Awsm::Bindgen::TypeMapper.new(aliases)
    # mapper.map_type(Awsm::Component::WIT::AST::TypeRef.new("user-id")) # => "UserId"
    # ```
    def initialize(@aliases : Hash(String, AST::Type) = {} of String => AST::Type)
    end

    # Maps a WIT `AST::Type` to its corresponding Crystal type annotation string.
    #
    # - `list<u8>` maps to `Bytes`; all other `list<T>` map to `Array(T)`.
    # - `option<T>` maps to `T?`.
    # - `result<T, E>` maps to `Awsm::Bindgen::Result(T, E)`.
    # - `tuple<A, B>` maps to `{A, B}`.
    # - `stream<T>` / `future<T>` / `error-context` map to typed handle wrappers.
    #
    # ```
    # mapper = Awsm::Bindgen::TypeMapper.new
    # opt = Awsm::Component::WIT::AST::OptionType.new(Awsm::Component::WIT::AST::PrimitiveType::U32)
    # mapper.map_type(opt) # => "UInt32?"
    # ```
    def map_type(type : AST::Type) : String
      case type
      when AST::PrimitiveType
        map_primitive(type)
      when AST::ListType
        if byte_list?(type)
          "Bytes"
        else
          "Array(#{map_type(type.element_type)})"
        end
      when AST::OptionType
        "#{map_type(type.some_type)}?"
      when AST::ResultType
        ok_t = type.ok_type ? map_type(type.ok_type.not_nil!) : "Nil"
        err_t = type.err_type ? map_type(type.err_type.not_nil!) : "Nil"
        "Awsm::Bindgen::Result(#{ok_t}, #{err_t})"
      when AST::TupleType
        if type.types.empty?
          "Nil"
        else
          "{#{type.types.map { |t| map_type(t) }.join(", ")}}"
        end
      when AST::StreamType
        elem_t = type.element_type ? map_type(type.element_type.not_nil!) : "Nil"
        "Awsm::Bindgen::StreamHandle(#{elem_t})"
      when AST::FutureType
        elem_t = type.element_type ? map_type(type.element_type.not_nil!) : "Nil"
        "Awsm::Bindgen::FutureHandle(#{elem_t})"
      when AST::ErrorContextType
        "Awsm::Bindgen::ErrorContextHandle"
      when AST::OwnType
        Naming.to_type_name(type.resource_name)
      when AST::BorrowType
        Naming.to_type_name(type.resource_name)
      when AST::TypeRef
        Naming.to_type_name(type.name)
      else
        "Awsm::Bindgen::ComponentValue"
      end
    end

    # Maps a list of WIT function result types to a Crystal return type string.
    #
    # Returns `"Nil"` for zero results, the mapped type for a single result, or
    # a Crystal tuple type `{T1, T2, ...}` for multiple results.
    #
    # ```
    # mapper = Awsm::Bindgen::TypeMapper.new
    # mapper.map_results([] of Awsm::Component::WIT::AST::Type) # => "Nil"
    # ```
    def map_results(results : Array(AST::Type)) : String
      case results.size
      when 0
        "Nil"
      when 1
        map_type(results[0])
      else
        "{#{results.map { |r| map_type(r) }.join(", ")}}"
      end
    end

    # Returns a Crystal expression that encodes `expr` (of WIT `type`) into an
    # `Awsm::Bindgen::ComponentValue`.
    #
    # ```
    # mapper = Awsm::Bindgen::TypeMapper.new
    # mapper.encode_expr(Awsm::Component::WIT::AST::PrimitiveType::U32, "count")
    # # => "Awsm::Bindgen::ComponentValue.u32(count)"
    # ```
    def encode_expr(type : AST::Type, expr : String, depth : Int32 = 0) : String
      resolved = resolve_alias(type)
      case resolved
      when AST::PrimitiveType
        encode_primitive(resolved, expr)
      when AST::ListType
        if byte_list?(resolved)
          "Awsm::Bindgen::ComponentValue.bytes(#{expr})"
        else
          v = "__v#{depth}"
          inner = encode_expr(resolved.element_type, v, depth + 1)
          "Awsm::Bindgen::ComponentValue.list(#{expr}.map { |#{v}| #{inner} })"
        end
      when AST::OptionType
        v = "__v#{depth}"
        inner = encode_expr(resolved.some_type, v, depth + 1)
        "Awsm::Bindgen::ComponentValue.option((#{v} = #{expr}).nil? ? nil : #{inner})"
      when AST::ResultType
        ok_t = resolved.ok_type ? map_type(resolved.ok_type.not_nil!) : "Nil"
        err_t = resolved.err_type ? map_type(resolved.err_type.not_nil!) : "Nil"
        v = "__v#{depth}"
        ok_enc = resolved.ok_type ? encode_expr(resolved.ok_type.not_nil!, v, depth + 1) : "Awsm::Bindgen::ComponentValue.unit"
        err_enc = resolved.err_type ? encode_expr(resolved.err_type.not_nil!, v, depth + 1) : "Awsm::Bindgen::ComponentValue.unit"
        "#{expr}.to_component_value(->(#{v} : #{ok_t}) { #{ok_enc} }, ->(#{v} : #{err_t}) { #{err_enc} })"
      when AST::TupleType
        if resolved.types.empty?
          "Awsm::Bindgen::ComponentValue.tuple([] of Awsm::Bindgen::ComponentValue)"
        else
          elems = resolved.types.each_with_index.map do |t, idx|
            encode_expr(t, "#{expr}[#{idx}]", depth + 1)
          end.join(", ")
          "Awsm::Bindgen::ComponentValue.tuple([#{elems}] of Awsm::Bindgen::ComponentValue)"
        end
      when AST::StreamType, AST::FutureType, AST::ErrorContextType, AST::OwnType, AST::BorrowType, AST::TypeRef
        "#{expr}.to_component_value"
      else
        expr
      end
    end

    # Returns a Crystal expression that decodes an `Awsm::Bindgen::ComponentValue`
    # `expr` into a Crystal value of WIT `type`.
    #
    # ```
    # mapper = Awsm::Bindgen::TypeMapper.new
    # mapper.decode_expr(Awsm::Component::WIT::AST::PrimitiveType::String, "val")
    # # => "val.as_string"
    # ```
    def decode_expr(type : AST::Type, expr : String, depth : Int32 = 0) : String
      resolved = resolve_alias(type)
      case resolved
      when AST::PrimitiveType
        decode_primitive(resolved, expr)
      when AST::ListType
        if byte_list?(resolved)
          "#{expr}.as_bytes"
        else
          v = "__v#{depth}"
          inner = decode_expr(resolved.element_type, v, depth + 1)
          "#{expr}.as_list.map { |#{v}| #{inner} }"
        end
      when AST::OptionType
        v = "__v#{depth}"
        inner = decode_expr(resolved.some_type, v, depth + 1)
        "((#{v} = #{expr}.as_option).nil? ? nil : #{inner})"
      when AST::ResultType
        ok_t = resolved.ok_type ? map_type(resolved.ok_type.not_nil!) : "Nil"
        err_t = resolved.err_type ? map_type(resolved.err_type.not_nil!) : "Nil"
        v = "__v#{depth}"
        ok_dec = resolved.ok_type ? decode_expr(resolved.ok_type.not_nil!, v, depth + 1) : "nil"
        err_dec = resolved.err_type ? decode_expr(resolved.err_type.not_nil!, v, depth + 1) : "nil"
        "Awsm::Bindgen::Result(#{ok_t}, #{err_t}).from_component_value(#{expr}, ->(#{v} : Awsm::Bindgen::ComponentValue) { #{ok_dec} }, ->(#{v} : Awsm::Bindgen::ComponentValue) { #{err_dec} })"
      when AST::TupleType
        if resolved.types.empty?
          "nil"
        else
          tvar = "__t#{depth}"
          elems = resolved.types.each_with_index.map do |t, idx|
            decode_expr(t, "#{tvar}[#{idx}]", depth + 1)
          end.join(", ")
          "(begin; #{tvar} = #{expr}.as_tuple; {#{elems}}; end)"
        end
      when AST::StreamType
        elem_t = resolved.element_type ? map_type(resolved.element_type.not_nil!) : "Nil"
        "Awsm::Bindgen::StreamHandle(#{elem_t}).from_component_value(#{expr})"
      when AST::FutureType
        elem_t = resolved.element_type ? map_type(resolved.element_type.not_nil!) : "Nil"
        "Awsm::Bindgen::FutureHandle(#{elem_t}).from_component_value(#{expr})"
      when AST::ErrorContextType
        "Awsm::Bindgen::ErrorContextHandle.from_component_value(#{expr})"
      when AST::OwnType
        "#{Naming.to_type_name(resolved.resource_name)}.from_component_value(#{expr})"
      when AST::BorrowType
        "#{Naming.to_type_name(resolved.resource_name)}.from_component_value(#{expr})"
      when AST::TypeRef
        "#{Naming.to_type_name(resolved.name)}.from_component_value(#{expr})"
      else
        expr
      end
    end

    private def resolve_alias(type : AST::Type, seen : Set(String) = Set(String).new) : AST::Type
      if type.is_a?(AST::TypeRef)
        if target = @aliases[type.name]?
          return type if seen.includes?(type.name)
          seen << type.name
          return resolve_alias(target, seen)
        end
      end
      type
    end

    private def byte_list?(list : AST::ListType) : Bool
      elem = resolve_alias(list.element_type)
      elem.is_a?(AST::PrimitiveType) && elem.u8?
    end

    private def map_primitive(prim : AST::PrimitiveType) : String
      case prim
      when AST::PrimitiveType::Bool   then "Bool"
      when AST::PrimitiveType::U8     then "UInt8"
      when AST::PrimitiveType::U16    then "UInt16"
      when AST::PrimitiveType::U32    then "UInt32"
      when AST::PrimitiveType::U64    then "UInt64"
      when AST::PrimitiveType::S8     then "Int8"
      when AST::PrimitiveType::S16    then "Int16"
      when AST::PrimitiveType::S32    then "Int32"
      when AST::PrimitiveType::S64    then "Int64"
      when AST::PrimitiveType::F32    then "Float32"
      when AST::PrimitiveType::F64    then "Float64"
      when AST::PrimitiveType::Char   then "Char"
      when AST::PrimitiveType::String then "String"
      else
        raise Error.new("Unsupported WIT primitive type: #{prim}")
      end
    end

    private def encode_primitive(prim : AST::PrimitiveType, expr : String) : String
      method = case prim
               when AST::PrimitiveType::Bool   then "bool"
               when AST::PrimitiveType::U8     then "u8"
               when AST::PrimitiveType::U16    then "u16"
               when AST::PrimitiveType::U32    then "u32"
               when AST::PrimitiveType::U64    then "u64"
               when AST::PrimitiveType::S8     then "s8"
               when AST::PrimitiveType::S16    then "s16"
               when AST::PrimitiveType::S32    then "s32"
               when AST::PrimitiveType::S64    then "s64"
               when AST::PrimitiveType::F32    then "f32"
               when AST::PrimitiveType::F64    then "f64"
               when AST::PrimitiveType::Char   then "char"
               when AST::PrimitiveType::String then "string"
               else
                 raise Error.new("Unsupported WIT primitive type: #{prim}")
               end
      "Awsm::Bindgen::ComponentValue.#{method}(#{expr})"
    end

    private def decode_primitive(prim : AST::PrimitiveType, expr : String) : String
      method = case prim
               when AST::PrimitiveType::Bool   then "as_bool"
               when AST::PrimitiveType::U8     then "as_u8"
               when AST::PrimitiveType::U16    then "as_u16"
               when AST::PrimitiveType::U32    then "as_u32"
               when AST::PrimitiveType::U64    then "as_u64"
               when AST::PrimitiveType::S8     then "as_s8"
               when AST::PrimitiveType::S16    then "as_s16"
               when AST::PrimitiveType::S32    then "as_s32"
               when AST::PrimitiveType::S64    then "as_s64"
               when AST::PrimitiveType::F32    then "as_f32"
               when AST::PrimitiveType::F64    then "as_f64"
               when AST::PrimitiveType::Char   then "as_char"
               when AST::PrimitiveType::String then "as_string"
               else
                 raise Error.new("Unsupported WIT primitive type: #{prim}")
               end
      "#{expr}.#{method}"
    end
  end
end
