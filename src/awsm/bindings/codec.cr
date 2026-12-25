module Awsm::Bindings
  # :nodoc:
  # Conversions between typed values and those of the component runtime, as far
  # as they do not depend on the names in a package.
  module Codec
    private alias Value = Component::Value
    private alias Values = Component::Values

    def self.list(value : Value?, type : Array(T).class, & : Value -> T) : Array(T) forall T
      items = value.as(Values::List).items
      Array(T).new(items.size) { |i| yield items.unsafe_fetch(i) }
    end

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

    def self.enum(value : Value?, type : E.class, labels : Array(String)) : E forall E
      E.from_value(labels.index!(value.as(Values::Enum).name))
    end

    def self.flags(value : Value?, type : E.class, labels : Array(String)) : E forall E
      E.from_value(value.as(Values::Flags).labels.reduce(0_u32) { |bits, label| bits | 1_u32 << labels.index!(label) })
    end

    # Checks the length of a list before anything is passed to a component, which
    # a wrong value would put out of use.
    def self.fixed(items : T, size : Int32) : T forall T
      return items if items.size == size
      raise Component::ValueError.new("expected #{size} elements, got #{items.size}")
    end

    def self.lower_list(items : Array(T), & : T -> Value) : Value forall T
      values = Array(Value).new(items.size)
      items.each { |item| values << yield item }
      Values::List.new(values)
    end

    def self.lower_map(items : Hash(K, V), & : K, V -> {Value, Value}) : Value forall K, V
      entries = Array({Value, Value}).new(items.size)
      items.each do |key, item|
        key, item = yield key, item
        entries << {key.as(Value), item.as(Value)}
      end
      Values::Map.new(entries)
    end

    def self.lower_option(value, &) : Value
      Values::Option.new(value.nil? ? nil : yield value)
    end

    def self.lower_result(value : T, & : T -> Value?) : Value forall T
      Values::Result.new(value.is_a?(Ok), yield value)
    end

    def self.lower_tuple(value : T, & : T -> Array(Value)) : Value forall T
      Values::Tuple.new(yield value)
    end

    def self.lower_enum(value : ::Enum, labels : Array(String)) : Value
      Values::Enum.new(labels[value.value]? || raise Component::ValueError.new("#{value} is not a case of #{value.class}"))
    end

    def self.lower_flags(value : ::Enum, labels : Array(String)) : Value
      Values::Flags.from_bits(labels, value.value)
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
