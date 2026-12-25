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
    ir.should contain %(awsm.1.body:\n  call void asm sideeffect "i32.const 0\\0Aglobal.set __awsm_quiet", "~{memory}"()\n)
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

  it "only exports what the host calls" do
    attributes = {"_start", "main", "__crystal_malloc64", "cabi_realloc", "a:b/c#f"}.map { |name| %(attributes #1 = { uwtable "wasm-export-name"="#{name}" }) }.join('\n')
    rewrite(attributes).scan(/-name"="([^"]*)"/).map(&.[1]).should eq ["_start", "cabi_realloc", "a:b/c#f"]
    rewrite(attributes, component: true).scan(/-name"="([^"]*)"/).map(&.[1]).should eq ["cabi_realloc", "a:b/c#f"]
  end
end
