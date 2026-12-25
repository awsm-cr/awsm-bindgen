require "../../spec_helper"

private alias Component = Awsm::Component

# Passes something to a component and back.
private def returned(stream : Awsm::Bindings::Stream(T)) : Awsm::Bindings::Stream(T) forall T
  context = Awsm::Bindings::Context.new(Component::Store.new)
  Awsm::Bindings::Stream(T).lift(stream.lower(context) { |item| item.as(Component::Value) }) { |value| value.as(T) }
end

private def returned(future : Awsm::Bindings::Future(T)) : Awsm::Bindings::Future(T) forall T
  context = Awsm::Bindings::Context.new(Component::Store.new)
  Awsm::Bindings::Future(T).lift(future.lower(context) { |item| item.as(Component::Value) }) { |value| value.as(T) }
end

describe Awsm::Bindings::Stream do
  it "reads elements in groups of a limited size" do
    stream = returned(Awsm::Bindings::Stream.of(["a", "b", "c"]))
    stream.read(2).should eq ["a", "b"]
    stream.read.should eq ["c"]
    stream.read.should be_nil
  end

  it "only has bytes if the elements are bytes" do
    expect_raises(Component::ValueError) { returned(Awsm::Bindings::Stream.of(["a"])).read_bytes }
    expect_raises(Component::ValueError) { returned(Awsm::Bindings::Stream.of([1_u16])).copy_to(IO::Memory.new) }
  end

  it "can be passed on once, and not be read before" do
    stream = Awsm::Bindings::Stream.of([1_u8])
    expect_raises(Component::ValueError, "received from a component") { stream.read }
    returned(stream)
    expect_raises(Component::ValueError, "passed on already") { returned(stream) }
    stream = Awsm::Bindings::Stream.of([1_u8])
    stream.close
    expect_raises(Component::ValueError, "passed on already") { returned(stream) }
  end

  it "passes on what it received" do
    returned(returned(Awsm::Bindings::Stream.of([1_u8]))).read.should eq [1_u8]
  end
end

describe Awsm::Bindings::StreamWriter do
  it "learns that nobody reads any more" do
    events = Channel(Symbol).new(3)
    stream = returned(Awsm::Bindings::Stream(String).new do |writer|
      writer.on_reader_gone { events.send(:gone) }
      events.send(:wanted) if writer.wait_for_reader
      writer.send("a")
      events.send(:refused) unless writer.write(["b", "c"])
    end)
    stream.read(1).should eq ["a"]
    stream.close
    Array.new(3) { events.receive }.should eq [:wanted, :gone, :refused]
  end
end

describe Awsm::Bindings::Future do
  it "has its value once" do
    future = returned(Awsm::Bindings::Future(String).new { "value" })
    future.read.should eq "value"
    expect_raises(Component::ValueError, "has no value") { future.read }
  end

  it "can be passed on once, and not be read before" do
    future = Awsm::Bindings::Future(String).new { "value" }
    expect_raises(Component::ValueError, "received from a component") { future.read }
    future.close
    expect_raises(Component::ValueError, "passed on already") { returned(future) }
  end
end
