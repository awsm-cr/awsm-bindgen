module Awsm::Bindings
  # :nodoc:
  # Conversions between typed values and those of the component runtime, as far
  # as they do not depend on the names in a package.
  module Codec
    # Alias for an untyped component runtime value.
    private alias Value = Component::Value

    # Alias for the component runtime value wrapper namespace.
    private alias Values = Component::Values

    # Lifts a component `list` *value* into an `Array(T)` by yielding each element.
    def self.list(value : Value?, type : Array(T).class, & : Value -> T) : Array(T) forall T
      items = value.as(Values::List).items
      Array(T).new(items.size) { |i| yield items.unsafe_fetch(i) }
    end

    # Lifts a component `map` *value* into a `Hash(K, V)` by yielding each key and entry value.
    def self.map(value : Value?, type : Hash(K, V).class, & : Value, Value -> {K, V}) : Hash(K, V) forall K, V
      entries = value.as(Values::Map).entries
      hash = Hash(K, V).new(initial_capacity: entries.size)
      entries.each do |key, item|
        key, item = yield key, item
        hash[key] = item
      end
      hash
    end

    # Yields the payload of an `option`, unless there is none.
    def self.option(value : Value?, &)
      payload = value.as(Values::Option).value
      payload.nil? ? nil : yield payload
    end

    # Yields which case of a `result` it is, and its payload.
    def self.result(value : Value?, &)
      result = value.as(Values::Result)
      yield result.ok?, result.payload
    end

    # Yields the values of a tuple or record.
    def self.fields(value : Value?, &)
      yield value.as(Values::Tuple | Values::Record).items
    end

    # Lifts a component `enum` *value* into *type* using the ordered WIT case *labels*.
    def self.enum(value : Value?, type : E.class, labels : Array(String)) : E forall E
      E.from_value(labels.index!(value.as(Values::Enum).name))
    end

    # Lifts a component `flags` *value* into the bitmask enum *type* using the ordered WIT *labels*.
    def self.flags(value : Value?, type : E.class, labels : Array(String)) : E forall E
      E.from_value(value.as(Values::Flags).labels.reduce(0_u32) { |bits, label| bits | 1_u32 << labels.index!(label) })
    end

    # Checks the length of a list before anything is passed to a component, which
    # a wrong value would put out of use.
    def self.fixed(items : T, size : Int32) : T forall T
      return items if items.size == size
      raise Component::ValueError.new("expected #{size} elements, got #{items.size}")
    end

    # Lowers an `Array(T)` of *items* into a component `Values::List` by yielding each element.
    def self.lower_list(items : Array(T), & : T -> Value) : Value forall T
      values = Array(Value).new(items.size)
      items.each { |item| values << yield item }
      Values::List.new(values)
    end

    # Lowers a `Hash(K, V)` of *items* into a component `Values::Map` by yielding each key-value pair.
    def self.lower_map(items : Hash(K, V), & : K, V -> {Value, Value}) : Value forall K, V
      entries = Array({Value, Value}).new(items.size)
      items.each do |key, item|
        key, item = yield key, item
        entries << {key.as(Value), item.as(Value)}
      end
      Values::Map.new(entries)
    end

    # Lowers an optional *value* into a component `Values::Option`, yielding when non-nil.
    def self.lower_option(value, &) : Value
      Values::Option.new(value.nil? ? nil : yield value)
    end

    # Lowers an `Ok` or `Err` *value* into a component `Values::Result`, yielding to lower its payload.
    def self.lower_result(value : T, & : T -> Value?) : Value forall T
      Values::Result.new(value.is_a?(Ok), yield value)
    end

    # Lowers a Crystal tuple *value* into a component `Values::Tuple` using the yielded element array.
    def self.lower_tuple(value : T, & : T -> Array(Value)) : Value forall T
      Values::Tuple.new(yield value)
    end

    # Lowers a Crystal enum *value* into a component `Values::Enum` using the ordered WIT *labels*.
    def self.lower_enum(value : ::Enum, labels : Array(String)) : Value
      Values::Enum.new(labels[value.value]? || raise Component::ValueError.new("#{value} is not a case of #{value.class}"))
    end

    # Lowers a Crystal flags enum *value* into a component `Values::Flags` using the ordered WIT *labels*.
    def self.lower_flags(value : ::Enum, labels : Array(String)) : Value
      Values::Flags.from_bits(labels, value.value)
    end

    # --- The same for values in the memory of a component ---

    # Alias for a direct view into a component's linear memory.
    private alias DirectValue = Component::DirectValue

    # Reads a `list` directly from component memory *value* into an `Array(T)`.
    def self.read_list(value : DirectValue, type : Array(T).class, & : DirectValue -> T) : Array(T) forall T
      Array(T).new(value.size) { |i| yield value[i] }
    end

    # Reads a `map` directly from component memory *value* into a `Hash(K, V)`.
    def self.read_map(value : DirectValue, type : Hash(K, V).class, & : DirectValue -> {K, V}) : Hash(K, V) forall K, V
      hash = Hash(K, V).new(initial_capacity: value.size)
      value.each do |entry|
        key, item = yield entry
        hash[key] = item
      end
      hash
    end

    # Reads an `enum` directly from component memory *value* into *type*.
    def self.read_enum(value : DirectValue, type : E.class) : E forall E
      E.from_value(value.case_index)
    end

    # Reads a `flags` bitmask directly from component memory *value* into *type*.
    def self.read_flags(value : DirectValue, type : E.class) : E forall E
      E.from_value(value.read(UInt32))
    end

    # Only a list with a fixed *size* has its place already.
    def self.write_list(items : Array(T), target : DirectValue, size : Int32? = nil, & : T, DirectValue ->) : Nil forall T
      size ? fixed(items, size) : target.allocate(items.size)
      items.each_with_index { |item, i| yield item, target[i] }
    end

    # Writes a `Hash(K, V)` of *items* directly into component memory at *target*.
    def self.write_map(items : Hash(K, V), target : DirectValue, & : K, V, DirectValue ->) : Nil forall K, V
      target.allocate(items.size)
      items.each_with_index { |(key, item), i| yield key, item, target[i] }
    end

    # Writes an optional *value* directly into component memory at *target*.
    def self.write_option(value, target : DirectValue, &) : Nil
      return target.write_case(0) if value.nil?
      target.write_case(1)
      yield value, target.payload
    end

    # Writes an `Ok` or `Err` *value* directly into component memory at *target*.
    def self.write_result(value, target : DirectValue, &) : Nil
      target.write_case(value.is_a?(Ok) ? 0 : 1)
      yield value, target
    end

    # Writes a tuple *value* directly into component memory at *target*.
    def self.write_tuple(value, target : DirectValue, &) : Nil
      yield value, target
    end

    # Writes an enum *value* directly into component memory at *target*, validating it is within *count* cases.
    def self.write_enum(value : ::Enum, target : DirectValue, count : Int32) : Nil
      raise Component::ValueError.new("#{value} is not a case of #{value.class}") unless 0 <= value.value < count
      target.write_case(value.value)
    end

    # Bits that are no flag are left out.
    def self.write_flags(value : ::Enum, target : DirectValue, count : Int32) : Nil
      target.write(value.value & (UInt32::MAX >> (32 - count)))
    end

    # The element type of streams and futures that the host creates. Values other
    # than integers pass through them as they are, whatever the type; reading ends
    # take on the type that the component declares.
    def self.element_type(type : T.class) : Component::Types::ValueType? forall T
      {% begin %}
        {% kinds = {UInt8 => :U8, Int8 => :S8, UInt16 => :U16, Int16 => :S16, UInt32 => :U32, Int32 => :S32, UInt64 => :U64, Int64 => :S64} %}
        {% if T == Nil %}
          nil
        {% elsif kind = kinds[T] %}
          Component::Types::{{ kind.id }}
        {% else %}
          Component::Types::STRING
        {% end %}
      {% end %}
    end
  end
end
