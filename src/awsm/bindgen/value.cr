module Awsm::Bindgen
  # Runtime representation of a WebAssembly Component Model value used by
  # generated `to_component_value` and `from_component_value` codecs, host
  # dispatchers, and guest wrappers.
  #
  # ```
  # val = Awsm::Bindgen::ComponentValue.string("hello")
  # val.as_string # => "hello"
  #
  # rec = Awsm::Bindgen::ComponentValue.record({
  #   "id" => Awsm::Bindgen::ComponentValue.u64(42_u64),
  # })
  # rec.as_record["id"].as_u64 # => 42_u64
  # ```
  struct ComponentValue
    # Discriminant identifying the Component Model value category stored in a
    # `ComponentValue`.
    #
    # ```
    # val = Awsm::Bindgen::ComponentValue.u32(7_u32)
    # val.kind.u32? # => true
    # ```
    enum Kind
      Unit
      Bool
      U8
      U16
      U32
      U64
      S8
      S16
      S32
      S64
      F32
      F64
      Char
      String
      Bytes
      List
      Record
      Variant
      Enum
      Flags
      Option
      ResultOk
      ResultErr
      Tuple
      Handle
    end

    # Internal tagged variant payload stored inside a `ComponentValue`.
    #
    # ```
    # vp = Awsm::Bindgen::ComponentValue::VariantPayload.new("some", Awsm::Bindgen::ComponentValue.u32(1_u32))
    # vp.tag # => "some"
    # ```
    class VariantPayload
      # Returns the WIT variant case name.
      getter tag : ::String
      # Returns the optional payload `ComponentValue`, or `nil` for unit cases.
      getter payload : ComponentValue?

      # Creates a new `VariantPayload` with the given `tag` and optional `payload`.
      def initialize(@tag : ::String, @payload : ComponentValue? = nil)
      end
    end

    # :nodoc:
    class Box
      getter value : ComponentValue?

      def initialize(@value : ComponentValue?)
      end
    end

    # :nodoc:
    alias Storage = Nil | ::Bool | UInt8 | UInt16 | UInt32 | UInt64 | Int8 | Int16 | Int32 | Int64 | Float32 | Float64 | ::Char | ::String | ::Bytes | Array(ComponentValue) | Hash(::String, ComponentValue) | VariantPayload | Box

    # Returns the `Kind` tag of this component value.
    getter kind : Kind

    # :nodoc:
    getter raw : Storage

    # :nodoc:
    def initialize(@kind : Kind, @raw : Storage)
    end

    # Creates a unit (`nil`) component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.unit.kind.unit? # => true
    # ```
    def self.unit : self
      new(Kind::Unit, nil)
    end

    # Creates a `bool` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.bool(true).as_bool # => true
    # ```
    def self.bool(value : ::Bool) : self
      new(Kind::Bool, value)
    end

    # Creates a `u8` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u8(255_u8).as_u8 # => 255_u8
    # ```
    def self.u8(value : UInt8) : self
      new(Kind::U8, value)
    end

    # Creates a `u16` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u16(1024_u16).as_u16 # => 1024_u16
    # ```
    def self.u16(value : UInt16) : self
      new(Kind::U16, value)
    end

    # Creates a `u32` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u32(42_u32).as_u32 # => 42_u32
    # ```
    def self.u32(value : UInt32) : self
      new(Kind::U32, value)
    end

    # Creates a `u64` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u64(42_u64).as_u64 # => 42_u64
    # ```
    def self.u64(value : UInt64) : self
      new(Kind::U64, value)
    end

    # Creates an `s8` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s8(-5_i8).as_s8 # => -5_i8
    # ```
    def self.s8(value : Int8) : self
      new(Kind::S8, value)
    end

    # Creates an `s16` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s16(-500_i16).as_s16 # => -500_i16
    # ```
    def self.s16(value : Int16) : self
      new(Kind::S16, value)
    end

    # Creates an `s32` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s32(-42).as_s32 # => -42
    # ```
    def self.s32(value : Int32) : self
      new(Kind::S32, value)
    end

    # Creates an `s64` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s64(-42_i64).as_s64 # => -42_i64
    # ```
    def self.s64(value : Int64) : self
      new(Kind::S64, value)
    end

    # Creates an `f32` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.f32(1.5_f32).as_f32 # => 1.5_f32
    # ```
    def self.f32(value : Float32) : self
      new(Kind::F32, value)
    end

    # Creates an `f64` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.f64(3.14).as_f64 # => 3.14
    # ```
    def self.f64(value : Float64) : self
      new(Kind::F64, value)
    end

    # Creates a `char` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.char('A').as_char # => 'A'
    # ```
    def self.char(value : ::Char) : self
      new(Kind::Char, value)
    end

    # Creates a `string` component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.string("hi").as_string # => "hi"
    # ```
    def self.string(value : ::String) : self
      new(Kind::String, value)
    end

    # Creates a `list<u8>` (`Bytes`) component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.bytes(Bytes[1, 2, 3]).as_bytes # => Bytes[1, 2, 3]
    # ```
    def self.bytes(value : ::Bytes) : self
      new(Kind::Bytes, value)
    end

    # Creates a `list<T>` component value.
    #
    # ```
    # list = Awsm::Bindgen::ComponentValue.list([Awsm::Bindgen::ComponentValue.u32(1_u32)])
    # list.as_list.size # => 1
    # ```
    def self.list(values : Array(ComponentValue)) : self
      new(Kind::List, values)
    end

    # Creates a `record` component value mapping WIT field names to values.
    #
    # ```
    # rec = Awsm::Bindgen::ComponentValue.record({"x" => Awsm::Bindgen::ComponentValue.s32(10)})
    # rec.as_record["x"].as_s32 # => 10
    # ```
    def self.record(fields : Hash(::String, ComponentValue)) : self
      new(Kind::Record, fields)
    end

    # Creates a `variant` component value with case `tag` and optional `payload`.
    #
    # ```
    # v = Awsm::Bindgen::ComponentValue.variant("ok", Awsm::Bindgen::ComponentValue.u32(1_u32))
    # tag, payload = v.as_variant
    # tag # => "ok"
    # ```
    def self.variant(tag : ::String, payload : ComponentValue? = nil) : self
      new(Kind::Variant, VariantPayload.new(tag, payload))
    end

    # Creates an `enum` discriminant component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.enum_val(2_u32).as_enum # => 2_u32
    # ```
    def self.enum_val(discriminant : UInt32) : self
      new(Kind::Enum, discriminant)
    end

    # Creates a `flags` bitmask component value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.flags(0b101_u64).as_flags # => 5_u64
    # ```
    def self.flags(bits : UInt64) : self
      new(Kind::Flags, bits)
    end

    # Creates an `option<T>` component value (`nil` for `none`, or a wrapped value for `some`).
    #
    # ```
    # Awsm::Bindgen::ComponentValue.option(nil).as_option # => nil
    # ```
    def self.option(value : ComponentValue?) : self
      new(Kind::Option, Box.new(value))
    end

    # Creates a successful `result<T, E>` component value.
    #
    # ```
    # v = Awsm::Bindgen::ComponentValue.result_ok(Awsm::Bindgen::ComponentValue.u32(1_u32))
    # v.kind.result_ok? # => true
    # ```
    def self.result_ok(value : ComponentValue? = nil) : self
      new(Kind::ResultOk, Box.new(value))
    end

    # Creates an error `result<T, E>` component value.
    #
    # ```
    # v = Awsm::Bindgen::ComponentValue.result_err(Awsm::Bindgen::ComponentValue.string("fail"))
    # v.kind.result_err? # => true
    # ```
    def self.result_err(value : ComponentValue? = nil) : self
      new(Kind::ResultErr, Box.new(value))
    end

    # Creates a `tuple<...>` component value.
    #
    # ```
    # t = Awsm::Bindgen::ComponentValue.tuple([Awsm::Bindgen::ComponentValue.u32(1_u32)])
    # t.as_tuple.size # => 1
    # ```
    def self.tuple(values : Array(ComponentValue)) : self
      new(Kind::Tuple, values)
    end

    # Creates an opaque resource, stream, future, or error-context handle value.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.handle(7_u32).as_handle # => 7_u32
    # ```
    def self.handle(id : UInt32) : self
      new(Kind::Handle, id)
    end

    # Extracts a `Bool` value, raising `TypeCastError` on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.bool(false).as_bool # => false
    # ```
    def as_bool : ::Bool
      expect_kind(Kind::Bool)
      @raw.as(::Bool)
    end

    # Extracts a `UInt8` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u8(1_u8).as_u8 # => 1_u8
    # ```
    def as_u8 : UInt8
      expect_kind(Kind::U8)
      @raw.as(UInt8)
    end

    # Extracts a `UInt16` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u16(2_u16).as_u16 # => 2_u16
    # ```
    def as_u16 : UInt16
      expect_kind(Kind::U16)
      @raw.as(UInt16)
    end

    # Extracts a `UInt32` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u32(3_u32).as_u32 # => 3_u32
    # ```
    def as_u32 : UInt32
      expect_kind(Kind::U32)
      @raw.as(UInt32)
    end

    # Extracts a `UInt64` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.u64(4_u64).as_u64 # => 4_u64
    # ```
    def as_u64 : UInt64
      expect_kind(Kind::U64)
      @raw.as(UInt64)
    end

    # Extracts an `Int8` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s8(-1_i8).as_s8 # => -1_i8
    # ```
    def as_s8 : Int8
      expect_kind(Kind::S8)
      @raw.as(Int8)
    end

    # Extracts an `Int16` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s16(-2_i16).as_s16 # => -2_i16
    # ```
    def as_s16 : Int16
      expect_kind(Kind::S16)
      @raw.as(Int16)
    end

    # Extracts an `Int32` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s32(-3).as_s32 # => -3
    # ```
    def as_s32 : Int32
      expect_kind(Kind::S32)
      @raw.as(Int32)
    end

    # Extracts an `Int64` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.s64(-4_i64).as_s64 # => -4_i64
    # ```
    def as_s64 : Int64
      expect_kind(Kind::S64)
      @raw.as(Int64)
    end

    # Extracts a `Float32` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.f32(1.5_f32).as_f32 # => 1.5_f32
    # ```
    def as_f32 : Float32
      expect_kind(Kind::F32)
      @raw.as(Float32)
    end

    # Extracts a `Float64` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.f64(2.5).as_f64 # => 2.5
    # ```
    def as_f64 : Float64
      expect_kind(Kind::F64)
      @raw.as(Float64)
    end

    # Extracts a `Char` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.char('z').as_char # => 'z'
    # ```
    def as_char : ::Char
      expect_kind(Kind::Char)
      @raw.as(::Char)
    end

    # Extracts a `String` value, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.string("ok").as_string # => "ok"
    # ```
    def as_string : ::String
      expect_kind(Kind::String)
      @raw.as(::String)
    end

    # Extracts a `Bytes` slice (`list<u8>`), raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.bytes(Bytes[9]).as_bytes # => Bytes[9]
    # ```
    def as_bytes : ::Bytes
      expect_kind(Kind::Bytes)
      @raw.as(::Bytes)
    end

    # Extracts an `Array(ComponentValue)` (`list<T>`), raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.list([] of Awsm::Bindgen::ComponentValue).as_list # => []
    # ```
    def as_list : Array(ComponentValue)
      expect_kind(Kind::List)
      @raw.as(Array(ComponentValue))
    end

    # Extracts a `Hash(String, ComponentValue)` (`record`), raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.record({} of String => Awsm::Bindgen::ComponentValue).as_record # => {}
    # ```
    def as_record : Hash(::String, ComponentValue)
      expect_kind(Kind::Record)
      @raw.as(Hash(::String, ComponentValue))
    end

    # Extracts a `{String, ComponentValue?}` tuple (`variant`), raising on kind mismatch.
    #
    # ```
    # tag, payload = Awsm::Bindgen::ComponentValue.variant("none").as_variant
    # tag # => "none"
    # ```
    def as_variant : {::String, ComponentValue?}
      expect_kind(Kind::Variant)
      vp = @raw.as(VariantPayload)
      {vp.tag, vp.payload}
    end

    # Extracts a `UInt32` enum discriminant, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.enum_val(0_u32).as_enum # => 0_u32
    # ```
    def as_enum : UInt32
      expect_kind(Kind::Enum)
      @raw.as(UInt32)
    end

    # Extracts a `UInt64` bitflags bitmask, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.flags(3_u64).as_flags # => 3_u64
    # ```
    def as_flags : UInt64
      expect_kind(Kind::Flags)
      @raw.as(UInt64)
    end

    # Extracts an optional `ComponentValue?` (`option<T>`), raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.option(nil).as_option # => nil
    # ```
    def as_option : ComponentValue?
      expect_kind(Kind::Option)
      @raw.as(Box).value
    end

    # Extracts a `{Bool, ComponentValue?}` pair for a `result<T, E>` value,
    # where the first element is `true` for `ok` and `false` for `err`.
    #
    # ```
    # ok, payload = Awsm::Bindgen::ComponentValue.result_ok(Awsm::Bindgen::ComponentValue.u32(1_u32)).as_result
    # ok # => true
    # ```
    def as_result : {::Bool, ComponentValue?}
      case @kind
      when Kind::ResultOk
        {true, @raw.as(Box).value}
      when Kind::ResultErr
        {false, @raw.as(Box).value}
      else
        raise Error.new("Expected ComponentValue kind ResultOk or ResultErr, got #{@kind}")
      end
    end

    # Extracts an `Array(ComponentValue)` (`tuple<...>`), raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.tuple([] of Awsm::Bindgen::ComponentValue).as_tuple # => []
    # ```
    def as_tuple : Array(ComponentValue)
      expect_kind(Kind::Tuple)
      @raw.as(Array(ComponentValue))
    end

    # Extracts a `UInt32` handle identifier, raising on kind mismatch.
    #
    # ```
    # Awsm::Bindgen::ComponentValue.handle(5_u32).as_handle # => 5_u32
    # ```
    def as_handle : UInt32
      expect_kind(Kind::Handle)
      @raw.as(UInt32)
    end

    private def expect_kind(expected : Kind) : Nil
      unless @kind == expected
        raise Error.new("Expected ComponentValue kind #{expected}, got #{@kind}")
      end
    end
  end

  # Strongly-typed representation of a WIT `result<T, E>` value.
  #
  # Either holds a success value of type `T` (`ok? == true`) or an error value
  # of type `E` (`err? == true`).
  #
  # ```
  # ok = Awsm::Bindgen::Result(Int32, String).ok(42)
  # ok.ok?    # => true
  # ok.unwrap # => 42
  #
  # err = Awsm::Bindgen::Result(Int32, String).err("not found")
  # err.err?       # => true
  # err.unwrap_err # => "not found"
  # ```
  struct Result(T, E)
    @ok : Bool
    @ok_value : T?
    @err_value : E?

    # :nodoc:
    def initialize(@ok : Bool, @ok_value : T?, @err_value : E?)
    end

    # Constructs a successful `Result(T, E)` wrapping `value`.
    #
    # ```
    # res = Awsm::Bindgen::Result(String, Int32).ok("done")
    # res.unwrap # => "done"
    # ```
    def self.ok(value : T) : self
      new(true, value, nil)
    end

    # Constructs a failed `Result(T, E)` wrapping `error`.
    #
    # ```
    # res = Awsm::Bindgen::Result(String, Int32).err(404)
    # res.unwrap_err # => 404
    # ```
    def self.err(error : E) : self
      new(false, nil, error)
    end

    # Returns `true` if this result represents success (`ok`).
    #
    # ```
    # Awsm::Bindgen::Result(Int32, String).ok(1).ok? # => true
    # ```
    def ok? : Bool
      @ok
    end

    # Returns `true` if this result represents failure (`err`).
    #
    # ```
    # Awsm::Bindgen::Result(Int32, String).err("bad").err? # => true
    # ```
    def err? : Bool
      !@ok
    end

    # Returns the `ok` value, or raises `Awsm::Bindgen::Error` if this is an `err`.
    #
    # ```
    # Awsm::Bindgen::Result(Int32, String).ok(99).unwrap # => 99
    # ```
    def unwrap : T
      raise Error.new("Called unwrap on an err Result: #{@err_value}") unless @ok
      {% if T == Nil %}
        nil
      {% else %}
        @ok_value.as(T)
      {% end %}
    end

    # Returns the `err` value, or raises `Awsm::Bindgen::Error` if this is an `ok`.
    #
    # ```
    # Awsm::Bindgen::Result(Int32, String).err("oops").unwrap_err # => "oops"
    # ```
    def unwrap_err : E
      raise Error.new("Called unwrap_err on an ok Result: #{@ok_value}") if @ok
      {% if E == Nil %}
        nil
      {% else %}
        @err_value.as(E)
      {% end %}
    end

    # Returns the `ok` value if present, or `nil` if this is an `err`.
    #
    # ```
    # Awsm::Bindgen::Result(Int32, String).err("x").ok_value # => nil
    # ```
    def ok_value : T?
      @ok ? @ok_value : nil
    end

    # Returns the `err` value if present, or `nil` if this is an `ok`.
    #
    # ```
    # Awsm::Bindgen::Result(Int32, String).ok(1).err_value # => nil
    # ```
    def err_value : E?
      @ok ? nil : @err_value
    end

    # Encodes this `Result` into a `ComponentValue` using `ok_encoder` and `err_encoder`.
    #
    # ```
    # res = Awsm::Bindgen::Result(Int32, String).ok(5)
    # cv = res.to_component_value(
    #   ->(v : Int32) { Awsm::Bindgen::ComponentValue.s32(v) },
    #   ->(e : String) { Awsm::Bindgen::ComponentValue.string(e) },
    # )
    # cv.kind.result_ok? # => true
    # ```
    def to_component_value(
      ok_encoder : Proc(T, ComponentValue),
      err_encoder : Proc(E, ComponentValue),
    ) : ComponentValue
      if @ok
        ComponentValue.result_ok(ok_encoder.call(unwrap))
      else
        ComponentValue.result_err(err_encoder.call(unwrap_err))
      end
    end

    # Decodes a `Result(T, E)` from a `ComponentValue` using `ok_decoder` and `err_decoder`.
    #
    # ```
    # cv = Awsm::Bindgen::ComponentValue.result_ok(Awsm::Bindgen::ComponentValue.s32(7))
    # res = Awsm::Bindgen::Result(Int32, String).from_component_value(
    #   cv,
    #   ->(v : Awsm::Bindgen::ComponentValue) { v.as_s32 },
    #   ->(e : Awsm::Bindgen::ComponentValue) { e.as_string },
    # )
    # res.unwrap # => 7
    # ```
    def self.from_component_value(
      value : ComponentValue,
      ok_decoder : Proc(ComponentValue, T),
      err_decoder : Proc(ComponentValue, E),
    ) : self
      is_ok, payload = value.as_result
      if is_ok
        {% if T == Nil %}
          ok(nil)
        {% else %}
          ok(ok_decoder.call(payload.not_nil!))
        {% end %}
      else
        {% if E == Nil %}
          err(nil)
        {% else %}
          err(err_decoder.call(payload.not_nil!))
        {% end %}
      end
    end
  end

  # Typed handle wrapper for a WASI 0.3 asynchronous `stream<T>`.
  #
  # ```
  # stream = Awsm::Bindgen::StreamHandle(UInt8).new(1_u32)
  # stream.handle # => 1_u32
  # ```
  struct StreamHandle(T)
    # Returns the underlying Component Model stream handle index.
    getter handle : UInt32

    # Creates a new `StreamHandle(T)` wrapping `handle`.
    def initialize(@handle : UInt32)
    end

    # Encodes this stream handle as a `ComponentValue`.
    #
    # ```
    # Awsm::Bindgen::StreamHandle(UInt8).new(3_u32).to_component_value.as_handle # => 3_u32
    # ```
    def to_component_value : ComponentValue
      ComponentValue.handle(@handle)
    end

    # Decodes a `StreamHandle(T)` from a `ComponentValue`.
    #
    # ```
    # val = Awsm::Bindgen::ComponentValue.handle(4_u32)
    # Awsm::Bindgen::StreamHandle(UInt8).from_component_value(val).handle # => 4_u32
    # ```
    def self.from_component_value(value : ComponentValue) : self
      new(value.as_handle)
    end
  end

  # Typed handle wrapper for a WASI 0.3 asynchronous `future<T>`.
  #
  # ```
  # fut = Awsm::Bindgen::FutureHandle(String).new(2_u32)
  # fut.handle # => 2_u32
  # ```
  struct FutureHandle(T)
    # Returns the underlying Component Model future handle index.
    getter handle : UInt32

    # Creates a new `FutureHandle(T)` wrapping `handle`.
    def initialize(@handle : UInt32)
    end

    # Encodes this future handle as a `ComponentValue`.
    #
    # ```
    # Awsm::Bindgen::FutureHandle(String).new(5_u32).to_component_value.as_handle # => 5_u32
    # ```
    def to_component_value : ComponentValue
      ComponentValue.handle(@handle)
    end

    # Decodes a `FutureHandle(T)` from a `ComponentValue`.
    #
    # ```
    # val = Awsm::Bindgen::ComponentValue.handle(6_u32)
    # Awsm::Bindgen::FutureHandle(String).from_component_value(val).handle # => 6_u32
    # ```
    def self.from_component_value(value : ComponentValue) : self
      new(value.as_handle)
    end
  end

  # Opaque handle wrapper for a WASI 0.3 `error-context` value.
  #
  # ```
  # err_ctx = Awsm::Bindgen::ErrorContextHandle.new(9_u32)
  # err_ctx.handle # => 9_u32
  # ```
  struct ErrorContextHandle
    # Returns the underlying Component Model error-context handle index.
    getter handle : UInt32

    # Creates a new `ErrorContextHandle` wrapping `handle`.
    def initialize(@handle : UInt32)
    end

    # Encodes this error-context handle as a `ComponentValue`.
    #
    # ```
    # Awsm::Bindgen::ErrorContextHandle.new(9_u32).to_component_value.as_handle # => 9_u32
    # ```
    def to_component_value : ComponentValue
      ComponentValue.handle(@handle)
    end

    # Decodes an `ErrorContextHandle` from a `ComponentValue`.
    #
    # ```
    # val = Awsm::Bindgen::ComponentValue.handle(9_u32)
    # Awsm::Bindgen::ErrorContextHandle.from_component_value(val).handle # => 9_u32
    # ```
    def self.from_component_value(value : ComponentValue) : self
      new(value.as_handle)
    end
  end

  # Interface implemented by component runtime adapters to invoke exported
  # component functions by name with `ComponentValue` arguments.
  #
  # Generated guest wrappers accept any object including `Invoker`.
  #
  # ```
  # class EchoInvoker
  #   include Awsm::Bindgen::Invoker
  #
  #   def call(name : String, args : Array(Awsm::Bindgen::ComponentValue)) : Array(Awsm::Bindgen::ComponentValue)
  #     args
  #   end
  # end
  # ```
  module Invoker
    # Invokes the exported component function `name` with `args` and returns its
    # result values.
    abstract def call(name : String, args : Array(ComponentValue)) : Array(ComponentValue)
  end

  # Registry collecting host-provided component function handlers keyed by
  # their Component Model import name.
  #
  # Generated host modules provide `#register_host_functions(registry)` to bind
  # all strongly-typed host methods in one call.
  #
  # ```
  # registry = Awsm::Bindgen::HostRegistry.new
  # registry.register("greet") do |args|
  #   [Awsm::Bindgen::ComponentValue.string("Hello, #{args[0].as_string}!")]
  # end
  # registry.call("greet", [Awsm::Bindgen::ComponentValue.string("world")])[0].as_string
  # # => "Hello, world!"
  # ```
  class HostRegistry
    include Invoker

    # Handler proc signature invoked for registered host functions.
    alias Handler = Proc(Array(ComponentValue), Array(ComponentValue))

    @handlers : Hash(String, Handler)

    # Creates an empty `HostRegistry`.
    def initialize
      @handlers = {} of String => Handler
    end

    # Registers a host function `handler` under `name`.
    #
    # ```
    # registry = Awsm::Bindgen::HostRegistry.new
    # registry.register("ping") { |_| [Awsm::Bindgen::ComponentValue.string("pong")] }
    # ```
    def register(name : String, &handler : Array(ComponentValue) -> Array(ComponentValue)) : Nil
      @handlers[name] = handler
    end

    # Returns `true` if a handler is registered for `name`.
    #
    # ```
    # registry = Awsm::Bindgen::HostRegistry.new
    # registry.has?("ping") # => false
    # ```
    def has?(name : String) : Bool
      @handlers.has_key?(name)
    end

    # Returns the list of all registered host function names.
    #
    # ```
    # registry = Awsm::Bindgen::HostRegistry.new
    # registry.names # => [] of String
    # ```
    def names : Array(String)
      @handlers.keys
    end

    # Invokes the registered handler for `name` with `args`, raising
    # `Awsm::Bindgen::Error` if `name` is not registered.
    #
    # ```
    # registry = Awsm::Bindgen::HostRegistry.new
    # registry.register("add") do |args|
    #   [Awsm::Bindgen::ComponentValue.s32(args[0].as_s32 + args[1].as_s32)]
    # end
    # registry.call("add", [
    #   Awsm::Bindgen::ComponentValue.s32(2),
    #   Awsm::Bindgen::ComponentValue.s32(3),
    # ])[0].as_s32 # => 5
    # ```
    def call(name : String, args : Array(ComponentValue)) : Array(ComponentValue)
      handler = @handlers[name]? || raise Error.new("Host function not registered: #{name}")
      handler.call(args)
    end
  end
end
