require "./spec_helper"

describe Awsm::Bindgen::ComponentValue do
  it "round-trips all primitive and compound component values" do
    Awsm::Bindgen::ComponentValue.unit.kind.unit?.should be_true
    Awsm::Bindgen::ComponentValue.bool(true).as_bool.should be_true
    Awsm::Bindgen::ComponentValue.u8(1_u8).as_u8.should eq(1_u8)
    Awsm::Bindgen::ComponentValue.u16(2_u16).as_u16.should eq(2_u16)
    Awsm::Bindgen::ComponentValue.u32(3_u32).as_u32.should eq(3_u32)
    Awsm::Bindgen::ComponentValue.u64(4_u64).as_u64.should eq(4_u64)
    Awsm::Bindgen::ComponentValue.s8(-1_i8).as_s8.should eq(-1_i8)
    Awsm::Bindgen::ComponentValue.s16(-2_i16).as_s16.should eq(-2_i16)
    Awsm::Bindgen::ComponentValue.s32(-3).as_s32.should eq(-3)
    Awsm::Bindgen::ComponentValue.s64(-4_i64).as_s64.should eq(-4_i64)
    Awsm::Bindgen::ComponentValue.f32(1.5_f32).as_f32.should eq(1.5_f32)
    Awsm::Bindgen::ComponentValue.f64(2.5).as_f64.should eq(2.5)
    Awsm::Bindgen::ComponentValue.char('A').as_char.should eq('A')
    Awsm::Bindgen::ComponentValue.string("hello").as_string.should eq("hello")
    Awsm::Bindgen::ComponentValue.bytes(Bytes[1, 2, 3]).as_bytes.should eq(Bytes[1, 2, 3])
    Awsm::Bindgen::ComponentValue.enum_val(2_u32).as_enum.should eq(2_u32)
    Awsm::Bindgen::ComponentValue.flags(0b101_u64).as_flags.should eq(5_u64)
    Awsm::Bindgen::ComponentValue.handle(9_u32).as_handle.should eq(9_u32)

    opt_some = Awsm::Bindgen::ComponentValue.option(Awsm::Bindgen::ComponentValue.u32(7_u32))
    opt_some.as_option.not_nil!.as_u32.should eq(7_u32)
    Awsm::Bindgen::ComponentValue.option(nil).as_option.should be_nil

    tag, payload = Awsm::Bindgen::ComponentValue.variant("text", Awsm::Bindgen::ComponentValue.string("hi")).as_variant
    tag.should eq("text")
    payload.not_nil!.as_string.should eq("hi")
  end

  it "raises Awsm::Bindgen::Error on kind mismatch" do
    expect_raises(Awsm::Bindgen::Error) do
      Awsm::Bindgen::ComponentValue.u32(1_u32).as_string
    end
  end
end

describe Awsm::Bindgen::Result do
  it "handles ok and err states and ComponentValue round-trips" do
    ok = Awsm::Bindgen::Result(Int32, String).ok(42)
    ok.ok?.should be_true
    ok.err?.should be_false
    ok.unwrap.should eq(42)
    ok.ok_value.should eq(42)
    ok.err_value.should be_nil

    cv = ok.to_component_value(
      ->(v : Int32) { Awsm::Bindgen::ComponentValue.s32(v) },
      ->(e : String) { Awsm::Bindgen::ComponentValue.string(e) },
    )
    decoded = Awsm::Bindgen::Result(Int32, String).from_component_value(
      cv,
      ->(v : Awsm::Bindgen::ComponentValue) { v.as_s32 },
      ->(e : Awsm::Bindgen::ComponentValue) { e.as_string },
    )
    decoded.unwrap.should eq(42)

    err = Awsm::Bindgen::Result(Int32, String).err("boom")
    err.err?.should be_true
    err.unwrap_err.should eq("boom")
    expect_raises(Awsm::Bindgen::Error) { err.unwrap }
  end
end

describe Awsm::Bindgen::HostRegistry do
  it "registers and invokes host functions" do
    reg = Awsm::Bindgen::HostRegistry.new
    reg.has?("add").should be_false
    reg.register("add") do |args|
      [Awsm::Bindgen::ComponentValue.s32(args[0].as_s32 + args[1].as_s32)]
    end
    reg.has?("add").should be_true
    reg.names.should eq(["add"])
    res = reg.call("add", [Awsm::Bindgen::ComponentValue.s32(10), Awsm::Bindgen::ComponentValue.s32(32)])
    res[0].as_s32.should eq(42)

    expect_raises(Awsm::Bindgen::Error) do
      reg.call("missing", [] of Awsm::Bindgen::ComponentValue)
    end
  end
end
