require "../../../spec_helper"
require "../../../../src/awsm/bindgen/build"
require "awsm-wat"

private def rewrite(ir : String) : {String, Array(String)}
  exports = [] of String
  text = String.build { |output| exports = Awsm::Bindgen::LLVMIR.rewrite(IO::Memory.new(ir), output, component: false) }
  {text, exports}
end

private PROCS = <<-IR
  define internal i32 @"~procProc(Int32, Int32)@a.cr:1"(i32 %i) #9 {
    ret i32 %i
  }
  define internal %"(Int32 | String)" @"~procProc(Tuple(Int32, UInt8), (Int32 | String))@a.cr:2"(ptr %0, %"Tuple(Int32, UInt8)" %x) #9 {
    ret %"(Int32 | String)" zeroinitializer
  }
  define internal void @"~procProc(Int32, NoReturn)@a.cr:3"(i32 %i) #14 {
    unreachable
  }
  declare double @convert(i32)
  define internal void @take(ptr %x) {
    store ptr @convert, ptr %x, align 4
    ret void
  }
  IR

describe Awsm::Bindgen::Procs do
  it "asks for the twins of procs that a call may get by mistake" do
    text, exports = rewrite(<<-IR)
      #{PROCS}
      define internal void @call(ptr %f) {
        %1 = call %Nil %f(i32 1)
        %2 = invoke %Nil %f(ptr %f, %"Tuple(Int32, UInt8)" %t)
                to label %a unwind label %b
        %3 = call i32 %f(i32 2)
        %4 = call i32 @other(i32 2)
      }
      IR
    exports.should eq %w(__awsm_twins.0 __awsm_proc.0 __awsm_twins.1 __awsm_proc.1)
    text.should contain "  %awsm.proc.1 = call ptr @__awsm_proc.0(ptr %f)\n  %1 = call %Nil %awsm.proc.1(i32 1)\n"
    text.should contain %(  %awsm.proc.2 = call ptr @__awsm_proc.0(ptr %f)\n  %2 = invoke %Nil %awsm.proc.2(ptr %f, %"Tuple(Int32, UInt8)" %t)\n)
    text.should contain "  %awsm.proc.3 = call ptr @__awsm_proc.1(ptr %f)\n  %3 = call i32 %awsm.proc.3(i32 2)\n"
    text.should contain "%4 = call i32 @other(i32 2)\n"
    # Not needed: the third returns nothing already.
    text.should contain <<-IR
      define internal void @awsm.twin.0.0(i32 %0) {
        %result = call i32 @"~procProc(Int32, Int32)@a.cr:1"(i32 %0)
        ret void
      }
      define internal void @awsm.twin.0.1(i32 %0) {
        %result = call double @convert(i32 %0)
        ret void
      }
      define internal void @awsm.twin.0.2(ptr %0, %"Tuple(Int32, UInt8)" %1) {
        %result = call %"(Int32 | String)" @"~procProc(Tuple(Int32, UInt8), (Int32 | String))@a.cr:2"(ptr %0, %"Tuple(Int32, UInt8)" %1)
        ret void
      }
      @__awsm_twins.0 = constant [7 x ptr]
      IR
    text.should contain <<-IR
      define internal i32 @awsm.twin.1.0(i32 %0) {
        call void @"~procProc(Int32, NoReturn)@a.cr:3"(i32 %0)
        unreachable
      }
      IR
  end

  it "leaves calls alone that only get procs of the right type" do
    text, exports = rewrite(<<-IR)
      #{PROCS}
      define internal void @call(ptr %f) {
        %1 = call %Nil %f(i64 1)
        %2 = call i32 %f(ptr %f, i32 2)
      }
      IR
    exports.should be_empty
    text.should contain "%1 = call %Nil %f(i64 1)\n  %2 = call i32 %f(ptr %f, i32 2)\n"
    text.should_not contain "__awsm_proc"
  end

  it "adds a table with the twins behind the one of the linker" do
    mod = Awsm::Text::Parser.parse(<<-WAT)
      (module
        (type $nothing (func (param i32)))
        (memory 1)
        (global $sum (export "sum") (mut i32) (i32.const 0))
        (table 4 4 funcref)
        (elem (i32.const 1) func $quiet $number $twin)
        (data (i32.const 64) "junk\\02\\00\\00\\00\\03\\00\\00\\00\\00\\00\\00\\00")
        (global (export "__awsm_twins.0") i32 (i32.const 68))
        (func $router (export "__awsm_proc.0") (param i32) (result i32) (local.get 0))
        (func $quiet (param i32) (global.set $sum (i32.add (global.get $sum) (local.get 0))))
        (func $number (param i32) (result i32) (call $quiet (local.get 0)) (i32.const 5))
        (func $twin (param i32) (drop (call $number (i32.mul (local.get 0) (i32.const 10)))))
        (func (export "run") (param i32)
          (block (call_indirect (type $nothing) (i32.const 1) (call $router (local.get 0))))))
      WAT
    Awsm::Bindgen::Procs.link(mod)
    Awsm::Validation::Validator.validate(mod)
    mod.tables[0].table_type.limits.min.should eq 8
    mod.exports.map(&.name).should eq %w(sum run)
    instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, Awsm::Runtime::Linker.new)
    {1, 2, 3}.each { |number| instance.call("run", [Awsm::Value.i32(number)]) }
    instance.export?("sum").as(Awsm::Runtime::Global).value.as_i32.should eq 21
    expect_raises(Awsm::Error::Trap) { instance.call("run", [Awsm::Value.i32(0)]) }
  end
end
