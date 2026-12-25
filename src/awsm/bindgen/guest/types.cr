module Awsm::Bindgen
  # :nodoc:
  # Types as a component uses them, with conversions from and to its memory.
  class GuestTypes < Types
    private alias Primitive = Component::AST::Primitive

    getter layouts : Layouts

    # `call` is an expression for the `Bindings::Call` at the place.
    def initialize(plan : Plan, unit : Unit, scope : Scope, @layouts : Layouts, @endpoints : Endpoints, @call : String = "_call")
      super(plan, unit, scope)
    end

    # The same place, for types that are written in another unit.
    def within(unit : Unit) : GuestTypes
      unit == @unit ? self : GuestTypes.new(@plan, unit, @scope, @layouts, @endpoints, @call)
    end

    # The same types as they are named in another scope.
    def from(scope : Scope) : GuestTypes
      GuestTypes.new(@plan, @unit, scope, @layouts, @endpoints, @call)
    end

    def error_context : String
      bindings("ErrorContext")
    end

    # A method of `Bindings::Memory`.
    def memory(method : String) : String
      bindings("Memory.#{method}")
    end

    # An address with an offset.
    def at(address : String, offset : Int) : String
      return address if offset == 0
      base, plus, before = address.rpartition(" + ")
      number = before.to_i64? unless plus.empty?
      number ? "#{base} + #{number + offset}" : "#{address} + #{offset}"
    end

    # The size of a value in memory, as argument for a method of the runtime.
    private def size(type : WIT::Type) : UInt32
      @layouts.layout(type).size
    end

    # Reads a value from an address. `depth` makes variables of nested blocks
    # differ.
    def load(type : WIT::Type, from : String, depth : Int32 = 1) : String
      @plan.count_type
      item = "_v#{depth}"
      case type
      in Primitive
        type.error_context? ? load_flat(type, from) : "#{memory("read")}(#{primitive(type)}, #{from})"
      in WIT::TypeDef  then load_named(type, from, depth)
      in WIT::ListType then load_list(type, from, depth)
      in WIT::MapType
        entry = @layouts.record([type.key, type.value] of WIT::Type)
        pair = "{#{load(type.key, item, depth + 1)}, #{load(type.value, at(item, entry.offsets[1]), depth + 1)}}"
        "#{memory("read_map")}(#{from}, #{crystal(type)}, #{entry.size}) { |#{item}| #{pair} }"
      in WIT::OptionType
        payload = load(type.payload, at(from, payload_offset(type)), depth)
        payload = "#{bindings("Some")}(#{crystal(type.payload)}).new(#{payload})" if nilable?(type.payload)
        "(#{flag(from)} ? #{payload} : nil)"
      in WIT::ResultType
        payload = at(from, payload_offset(type))
        "(#{flag(from)} ? #{load_case("Err", type.error, payload, depth)} : #{load_case("Ok", type.ok, payload, depth)})"
      in WIT::TupleType
        offsets = @layouts.layout(type).offsets
        items = type.types.map_with_index { |part, i| load(part, at(from, offsets[i]), depth) }
        "#{crystal(type)}.new(#{items.join(", ")})"
      in WIT::StreamType, WIT::FutureType, WIT::OwnType, WIT::BorrowType then load_flat(type, from)
      end
    end

    # Reads a value that is a single number.
    private def load_flat(type : WIT::Type, from : String) : String
      lift(type, ["#{memory("read")}(#{external("Int32")}, #{from})"]).not_nil!
    end

    # Whether the first byte is not zero.
    private def flag(from : String) : String
      "#{memory("read")}(#{external("Bool")}, #{from})"
    end

    private def payload_offset(type : WIT::Type) : UInt32
      @layouts.layout(type).payload_offset
    end

    private def load_case(name : String, type : WIT::Type?, from : String, depth : Int32) : String
      "#{bindings(name)}(#{crystal(type)}).new(#{type ? load(type, from, depth) : "nil"})"
    end

    private def load_list(type : WIT::ListType, from : String, depth : Int32) : String
      item = "_v#{depth}"
      if bytes?(type)
        return "#{memory("read")}(#{external("Bytes")}, #{from})" unless type.length
        return "#{memory("read_fixed")}(#{from}, #{type.length})"
      end
      element = load(type.element, item, depth + 1)
      return "#{memory("read_list")}(#{from}, #{crystal(type)}, #{size(type.element)}) { |#{item}| #{element} }" unless type.length
      "#{memory("read_fixed")}(#{from}, #{crystal(type)}, #{type.length}, #{size(type.element)}) { |#{item}| #{element} }"
    end

    private def load_named(type : WIT::TypeDef, from : String, depth : Int32) : String
      original, unit = @plan.original(type, @unit)
      definition = original.definition
      return within(unit).load(definition, from, depth) if definition.is_a?(WIT::Type)
      "#{name(type)}.load(#{from}, #{@call})"
    end

    # Writes an expression of the Crystal type to an address.
    def store(type : WIT::Type, value : String, to : String, depth : Int32 = 1) : String
      @plan.count_type
      item = "_v#{depth}"
      case type
      in Primitive
        type.error_context? ? store_flat(type, value, to) : "#{memory("write")}(#{value}, #{to})"
      in WIT::TypeDef  then store_named(type, value, to, depth)
      in WIT::ListType then store_list(type, value, to, depth)
      in WIT::MapType
        entry = @layouts.record([type.key, type.value] of WIT::Type)
        place = "_p#{depth}"
        parts = "#{store(type.key, "_k#{depth}", place, depth + 1)}; #{store(type.value, item, at(place, entry.offsets[1]), depth + 1)}"
        "#{memory("write_map")}(#{value}, #{to}, #{entry.size}, #{@call}) { |_k#{depth}, #{item}, #{place}| #{parts} }"
      in WIT::OptionType
        payload = nilable?(type.payload) ? "#{item}.value" : item
        "#{memory("write_option")}(#{value}, #{to}) { |#{item}| #{store(type.payload, payload, at(to, payload_offset(type)), depth + 1)} }"
      in WIT::ResultType
        payload = at(to, payload_offset(type))
        ok = type.ok.try { |part| store(part, "#{item}.value", payload, depth + 1) } || "nil"
        error = type.error.try { |part| store(part, "#{item}.error", payload, depth + 1) } || "nil"
        "#{memory("write_result")}(#{value}, #{to}) { |#{item}| #{item}.is_a?(#{bindings("Ok")}) ? #{ok} : #{error} }"
      in WIT::TupleType
        offsets = @layouts.layout(type).offsets
        parts = type.types.map_with_index { |part, i| store(part, "#{item}[#{i}]", at(to, offsets[i]), depth + 1) }
        "#{memory("write_parts")}(#{value}) { |#{parts.empty? ? "_" : item}| #{parts.empty? ? "nil" : parts.join("; ")} }"
      in WIT::StreamType, WIT::FutureType, WIT::OwnType, WIT::BorrowType then store_flat(type, value, to)
      end
    end

    private def store_flat(type : WIT::Type, value : String, to : String) : String
      "#{memory("write")}(#{lower(type, value).not_nil![0]}, #{to})"
    end

    private def store_list(type : WIT::ListType, value : String, to : String, depth : Int32) : String
      if bytes?(type)
        return "#{memory("write")}(#{value}, #{to})" unless type.length
        return "#{memory("write_fixed")}(#{value}, #{to}, #{type.length})"
      end
      return "#{memory("write_numbers")}(#{value}, #{to})" if number?(type.element) && !type.length
      item, place = "_v#{depth}", "_p#{depth}"
      element = store(type.element, item, place, depth + 1)
      return "#{memory("write_list")}(#{value}, #{to}, #{size(type.element)}, #{@call}) { |#{item}, #{place}| #{element} }" unless type.length
      "#{memory("write_fixed")}(#{value}, #{to}, #{type.length}, #{size(type.element)}) { |#{item}, #{place}| #{element} }"
    end

    private def store_named(type : WIT::TypeDef, value : String, to : String, depth : Int32) : String
      original, unit = @plan.original(type, @unit)
      definition = original.definition
      return within(unit).store(definition, value, to, depth) if definition.is_a?(WIT::Type)
      "#{value}.store(#{to}, #{@call})"
    end

    # Whether arrays have the elements as they are in memory.
    private def number?(type : WIT::Type) : Bool
      primitive = structure(type)
      primitive.is_a?(Primitive) && !(primitive.bool? || primitive.char? || primitive.string? || primitive.error_context?)
    end

    # The core values for an expression of the Crystal type. Returns nil for what
    # has to go through memory.
    def lower(type : WIT::Type, value : String) : Array(String)?
      case type
      when Primitive     then lower_primitive(type, value)
      when WIT::TypeDef  then lower_named(type, value)
      when WIT::ListType then pointer(value, "size") if !type.length && (bytes?(type) || number?(type.element))
      when WIT::OwnType  then [exported?(type.resource) ? "#{name(type.resource)}::TYPE.give(#{value})" : "#{value}.release"]
      when WIT::BorrowType
        # Imports cannot mention a resource that is exported (a world gives them one
        # that is imported), and results cannot contain what is lent. So nothing calls
        # code for that.
        [exported?(type.resource) ? UNUSED : "#{value}.handle"]
      when WIT::StreamType, WIT::FutureType
        endpoint = @endpoints.reference(type, self, @scope)
        [endpoint ? "#{value}.lower(#{endpoint})" : UNUSED]
      end
    end

    private def lower_primitive(type : Primitive, value : String) : Array(String)
      case type
      in .bool?                          then ["(#{value} ? 1 : 0)"]
      in .char?                          then ["#{value}.ord"]
      in .string?                        then pointer(value, "bytesize")
      in .error_context?                 then ["#{value}.handle"]
      in .u8?, .s8?, .u16?, .s16?, .u32? then ["#{value}.to_i32!"]
      in .u64?                           then ["#{value}.to_i64!"]
      in .s32?, .s64?, .f32?, .f64?      then [value]
      end
    end

    # Whether `#lower` passes the address of the value itself on.
    def pointer?(type : WIT::Type) : Bool
      case type
      when Primitive     then type.string?
      when WIT::ListType then !type.length && (bytes?(type) || number?(type.element))
      when WIT::TypeDef
        original, unit = @plan.original(type, @unit)
        definition = original.definition
        definition.is_a?(WIT::Type) && within(unit).pointer?(definition)
      else false
      end
    end

    private def pointer(value : String, size : String) : Array(String)
      ["#{memory("address")}(#{value}.to_unsafe)", "#{value}.#{size}"]
    end

    private def lower_named(type : WIT::TypeDef, value : String) : Array(String)?
      original, unit = @plan.original(type, @unit)
      case definition = original.definition
      when WIT::Type                     then within(unit).lower(definition, value)
      when WIT::EnumType, WIT::FlagsType then ["#{value}.value.to_i32!"]
      end
    end

    # Converts core values to the Crystal type. Returns nil for what has to go
    # through memory.
    def lift(type : WIT::Type, values : Array(String)) : String?
      case type
      when Primitive     then lift_primitive(type, values)
      when WIT::TypeDef  then lift_named(type, values)
      when WIT::ListType then "#{memory("bytes")}(#{values.join(", ")})" if bytes?(type) && !type.length
      when WIT::OwnType
        exported?(type.resource) ? "#{name(type.resource)}::TYPE.take(#{values[0]})" : "#{name(type.resource)}.new(#{values[0]})"
      when WIT::BorrowType
        exported?(type.resource) ? "#{name(type.resource)}::TYPE.get(#{values[0]})" : "#{@call}.borrow(#{name(type.resource)}.new(#{values[0]}))"
      when WIT::StreamType, WIT::FutureType
        endpoint = @endpoints.reference(type, self, @scope)
        endpoint ? "#{crystal(type)}.new(#{values[0]}, #{endpoint})" : UNUSED
      end
    end

    # Stands for the conversion of streams and futures that no function of the
    # world has in its type, so that nothing can get here.
    private UNUSED = %(raise("no function uses this type"))

    private def lift_primitive(type : Primitive, values : Array(String)) : String
      value = values[0]
      case type
      in .bool?                     then "(#{value} != 0)"
      in .char?                     then "#{value}.unsafe_chr"
      in .string?                   then "#{memory("string")}(#{values.join(", ")})"
      in .error_context?            then "#{error_context}.new(handle: #{value})"
      in .u8?                       then "#{value}.to_u8!"
      in .s8?                       then "#{value}.to_i8!"
      in .u16?                      then "#{value}.to_u16!"
      in .s16?                      then "#{value}.to_i16!"
      in .u32?                      then "#{value}.to_u32!"
      in .u64?                      then "#{value}.to_u64!"
      in .s32?, .s64?, .f32?, .f64? then value
      end
    end

    private def lift_named(type : WIT::TypeDef, values : Array(String)) : String?
      original, unit = @plan.original(type, @unit)
      case definition = original.definition
      when WIT::Type      then within(unit).lift(definition, values)
      when WIT::EnumType  then "#{name(type)}.from_value(#{values[0]})"
      when WIT::FlagsType then "#{name(type)}.new(#{values[0]}.to_u32!)"
      end
    end
  end
end
