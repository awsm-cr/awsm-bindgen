require "../../spec_helper"

bindings "spec/awsm/bindings/echo.wit", world: "echo"

# Types that the Rust toolchain does not support, or not in both directions.
describe "bindings for echo.wat" do
  echo = Echo.instantiate(Awsm::Component::Store.new, Awsm::Component::Linker.new,
    Awsm::Component.load(Awsm::Component::Text::Parser.parse(File.read("#{__DIR__}/echo.wat"))))

  it "pass unions" do
    [Echo::Thing.number(UInt64::MAX), Echo::Thing.text("three"), Echo::Thing.names(["a", "bcd"])].each do |thing|
      echo.echo_thing(thing).should eq thing
    end
  end

  it "pass error contexts" do
    echo.echo_error(Awsm::Component::ErrorContext.new("broken")).message.should eq "broken"
  end
end
