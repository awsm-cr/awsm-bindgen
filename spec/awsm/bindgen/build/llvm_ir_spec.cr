require "../../../spec_helper"
require "../../../../src/awsm/bindgen/build"

private def rewrite(ir : String, component = false) : String
  String.build { |output| Awsm::Bindgen::LLVMIR.rewrite(IO::Memory.new(ir), output, component) }
end

describe Awsm::Bindgen::LLVMIR do
  it "turns landing pads into funclets that only take the exception" do
    ir = rewrite(<<-IR)
      define i32 @"*run:Int32"() #0 personality ptr @__crystal_personality {
      entry:
        %0 = invoke i32 @f()
                to label %out unwind label %"a rescue"

      out:                                              ; preds = %entry
        br label %exit

      "a rescue":                                       ; preds = %entry
        %1 = landingpad %landing_pad
                cleanup
        %2 = extractvalue %landing_pad %1, 1
        br label %exit

      exit:
        %3 = phi i32 [ %0, %out ], [ %2, %"a rescue" ]
        ret i32 %3
      }
      IR
    ir.should contain %(personality ptr @__gxx_wasm_personality_v0 {)
    ir.should contain %("a rescue":                                       ; preds = %entry\n  %awsm.1.switch = catchswitch within none [label %awsm.1.catch] unwind to caller\n)
    ir.should contain %(  %1 = insertvalue %landing_pad %awsm.1.half, i32 %awsm.1.type, 1\n  %2 = extractvalue %landing_pad %1, 1\n)
    ir.should contain "phi i32 [ %0, %out ], [ %2, %awsm.1.body ]"
    ir.should_not contain "landingpad"
    ir.should_not contain "cleanup"
  end

  it "replaces what the standard library does instead of raising" do
    ir = rewrite(<<-IR)
      define void @__crystal_raise(ptr %ex) #5 {
        call void @exit(i32 1)
        unreachable
      }
      define internal void @other() {
        call void @__crystal_raise(ptr null)
        unreachable
      }
      IR
    ir.should_not contain "@exit"
    ir.should contain "call void @llvm.wasm.throw(i32 0, ptr %exception)"
    ir.should contain "define internal void @other() {\n  call void @__crystal_raise(ptr null)"
  end

  it "puts the variables of the garbage collector between two others" do
    rewrite(<<-IR).lines.first(5).should eq <<-IR.lines
      @__awsm_own_start = external global i8
      @"Awsm::Bindings::Runtime::Heap::size" = internal global i64 0
      @"Awsm::Bindings::Runtime::Heap:Module:type_id" = internal constant i32 1
      @"Awsm::Bindings::Runtime::finalizer" = global ptr null
      @__awsm_own_end = external global i8
      IR
      @"Awsm::Bindings::Runtime::Heap:Module:type_id" = internal constant i32 1
      @"Awsm::Bindings::Runtime::finalizer" = global ptr null
      @__awsm_own_start = global i32 0
      @"Awsm::Bindings::Runtime::Heap::size" = internal global i64 0
      @__awsm_own_end = global i32 0
      IR
  end

  it "only exports what the host calls" do
    attributes = {"_start", "main", "__crystal_malloc64", "cabi_realloc", "a:b/c#f"}.map { |name| %(attributes #1 = { uwtable "wasm-export-name"="#{name}" }) }.join('\n')
    rewrite(attributes).scan(/-name"="([^"]*)"/).map(&.[1]).should eq ["_start", "a:b/c#f"]
    sockets = %(declare void @"wasi:sockets/network@0.2.12#f"(i32)\n)
    rewrite(sockets + attributes).scan(/-name"="([^"]*)"/).map(&.[1]).should eq ["_start", "cabi_realloc", "a:b/c#f"]
    rewrite(attributes, component: true).scan(/-name"="([^"]*)"/).map(&.[1]).should eq ["cabi_realloc", "a:b/c#f"]
  end
end
