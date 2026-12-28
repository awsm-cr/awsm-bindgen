require "../../spec_helper"

bindings "spec/awsm/bindings/optional.wit", world: "optional"

# A component that exports `name` with a function `value` which returns 7.
private def optional(name : String) : {Awsm::Component::Instance, Awsm::Component::CompiledComponent}
  component = Awsm::Component.load(Awsm::Component::Text::Parser.parse(<<-WAT))
    (component
      (core module $M (func (export "value") (result i32) (i32.const 7)))
      (core instance $m (instantiate $M))
      (func $value (result u32) (canon lift (core func $m "value")))
      (instance $i (export "value" (func $value)))
      (export "#{name}" (instance $i)))
    WAT
  {Awsm::Component::Linker.new.instantiate(Awsm::Component::Store.new, component), component}
end

describe "interfaces that a component may export" do
  it "are found without the others" do
    instance, component = optional("test:optional/first")
    Optional::Exports::Test::Optional::First.from?(instance, component).not_nil!.value.should eq 7
    Optional::Exports::Test::Optional::Second.from?(instance, component).should be_nil
  end

  it "need the types of the world" do
    instance, component = optional("test:optional/second")
    expect_raises(Awsm::Component::LinkError, "export `test:optional/second`") do
      Optional::Exports::Test::Optional::Second.from?(instance, component)
    end
  end
end
