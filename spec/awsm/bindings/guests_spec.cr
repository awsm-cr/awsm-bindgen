require "./guests"

include Awsm::Bindings

# Specs for functions that the guests have in common. `functions` is the exported
# interface with them, and `types` the module with their types.
private macro it_passes_values(functions, types)
  it "passes every primitive" do
    functions = {{ functions }}
    value = {{ types }}::Scalars.new(true, -8_i8, 200_u8, -300_i16, 60_000_u16, -70_000_i32, 4_000_000_000_u32,
      Int64::MIN, UInt64::MAX, 1.5_f32, -0.25, '\u{1F980}', "naïve \0 text")
    functions.echo_scalars(value).should eq value
  end

  it "passes every compound type" do
    functions = {{ functions }}
    shapes = [
      {{ types }}::Shape.none,
      {{ types }}::Shape.circle(2.5),
      {{ types }}::Shape.label("round"),
      {{ types }}::Shape.tagged({ {{ types }}::Color::DarkBlue, {{ types }}::Access::Read | {{ types }}::Access::All_ }),
      {{ types }}::Shape.tagged({ {{ types }}::Color::Nil_, {{ types }}::Access::None }),
    ]
    nested = ->(maybe : Some(UInt32?)?, missing : String?) { {{ types }}::Nested.new(
      shapes: shapes,
      maybe: maybe,
      missing: missing,
      outcomes: [Ok.new("fine"), Err.new(shapes[2])],
      grid: [[1_u16, 2_u16], [] of UInt16, [3_u16]],
      bytes: Bytes[0, 127, 255],
      index: {"warm" => [{{ types }}::Color::Red], "none" => [] of {{ types }}::Color},
      corners: [-1_i16, 0_i16, 1_i16, 2_i16],
      digest: Bytes[1, 2, 3, 4],
      hash_: 5_u32,
      class_: "first") }
    [nested.call(Some(UInt32?).new(nil), nil), nested.call(nil, ""), nested.call(Some(UInt32?).new(7_u32), "here")].each do |value|
      functions.echo_nested(value).should eq value
    end
  end

  it "passes results with and without payloads" do
    functions = {{ functions }}
    functions.invert(Ok.new).should eq Err.new
    functions.invert(Err.new).should eq Ok.new
    functions.check(Ok.new(1_u32)).should eq Ok.new
    functions.check(Err.new({{ types }}::Shape.circle(1.0))).should eq Err.new({{ types }}::Shape.circle(1.0))
  end

  it "calls async functions, several at a time" do
    functions = {{ functions }}
    shape = {{ types }}::Shape.label("late")
    results = Channel({{ types }}::Shape?).new
    3.times { |i| spawn { results.send functions.slow(shape, i.to_u32) } }
    Array.new(3) { results.receive }.compact.should eq [shape, shape]
  end

  it "rejects lists of the wrong length" do
    functions = {{ functions }}
    value = {{ types }}::Nested.new([] of {{ types }}::Shape, nil, nil, [] of Ok(String) | Err({{ types }}::Shape), [] of Array(UInt16), Bytes.empty,
      {} of String => Array({{ types }}::Color), [1_i16], Bytes[1, 2, 3, 4], 0_u32, "")
    expect_raises(Awsm::Component::ValueError, "expected 4 elements, got 1") { functions.echo_nested(value) }
    functions.invert(Ok.new).should eq Err.new
  end
end

private macro it_transfers(functions, types)
  it "passes streams of bytes" do
    functions = {{ functions }}
    stream = functions.bytes(Stream(UInt8).new { |writer| writer.copy_from(IO::Memory.new("HAL")) })
    io = IO::Memory.new
    stream.copy_to(io).should eq 3
    io.to_s.should eq "IBM"

    stream = functions.bytes(Stream.of(Bytes[1, 2]))
    read = [] of UInt8
    while bytes = stream.read_bytes(1)
      read.concat(bytes)
    end
    read.should eq [2, 3]
  end

  it "passes streams of other types" do
    functions = {{ functions }}
    shapes = [{{ types }}::Shape.circle(1.0), {{ types }}::Shape.none, {{ types }}::Shape.label("x")]
    read = [] of {{ types }}::Shape
    functions.shapes(Stream.of(shapes)).each { |shape| read << shape }
    read.should eq shapes
  end

  it "passes streams without elements" do
    functions = {{ functions }}
    functions.count(Stream(Nil).new { |writer| 3.times { writer.send(nil) } }).should eq 3
  end

  it "tells writers when a stream is closed early" do
    functions = {{ functions }}
    gone = Channel(Bool).new(1)
    stream = functions.shapes(Stream({{ types }}::Shape).new do |writer|
      writer.wait_for_reader
      while writer.send({{ types }}::Shape.none)
      end
      gone.send(true)
    end)
    stream.read(1).should eq [{{ types }}::Shape.none]
    stream.close
    gone.receive.should be_true
  end

  it "passes futures" do
    functions = {{ functions }}
    future = functions.later(Future({{ types }}::Shape).new { {{ types }}::Shape.circle(3.0) })
    future.read.should eq Ok.new({{ types }}::Shape.circle(3.0))
    expect_raises(Awsm::Component::ValueError) { future.read }
    functions.signal(Future(Nil).new { }).read.should be_nil
  end
end

describe "imports" do
  it "are what the host implements for the world itself" do
    host = Guests::Host.new
    instance = Guests.caller(host)
    note = Caller::Note.new("hello", Caller::Color::Red)
    instance.run(note).should eq 41
    host.notes.should eq [note]
    instance.clock.now.should eq 42
  end

  it "check what the host returns" do
    host = Guests::ForgingHost.new
    host.shape = Guests::Host::Shape.tagged({Guests::Host::Values::Color.new(3), Guests::Host::Values::Access::Read})
    expect_raises(Awsm::Component::ValueError, "3 is not a case of") { Guests.caller(host).passed_on.check(Ok.new(1_u32)) }

    host = Guests::ForgingHost.new
    host.shape = Guests::Host::Shape.tagged({Guests::Host::Values::Color::Red, Guests::Host::Values::Access.new(0xF1_u32)})
    result = Guests.caller(host).passed_on.check(Ok.new(1_u32)).as(Err)
    result.error.kind.as(Guests::Host::Shape::Tagged).value[1].value.should eq 1

    host = Guests::ForgingHost.new
    host.corners = [1_i16]
    value = Guests::Host::Values::Nested.new([] of Guests::Host::Shape, nil, nil, [] of Ok(String) | Err(Guests::Host::Shape), [] of Array(UInt16), Bytes.empty,
      {} of String => Array(Guests::Host::Values::Color), Array.new(4, 0_i16), Bytes.new(4), 0_u32, "")
    expect_raises(Awsm::Component::ValueError, "expected 4 elements, got 1") { Guests.caller(host).passed_on.echo_nested(value) }
  end

  it "can be implemented by a host of each call" do
    host = Guests::Host.new
    linker = Awsm::Component::Linker.new
    hosts = [] of Awsm::Component::Store
    Caller.link(linker) { |caller| hosts << caller.store; host }
    Caller::Clock.link(linker) { host }
    Caller::Test::Kinds::Values.link(linker) { host }
    Caller::Test::Kinds::Objects.link(linker) { host }
    Caller::Test::Kinds::Transfers.link(linker) { host }
    store = Awsm::Component::Store.new
    Guests.environment.call(linker, store)
    Caller.instantiate(store, linker, Guests::CALLER).run(Caller::Note.new("", Caller::Color::Red))
    hosts.should eq [store]
  end

  it_passes_values(Guests.caller.passed_on, Caller::Test::Kinds::Values)
  it_transfers(Guests.caller.passed_on, Caller::Test::Kinds::Values)

  it "pass error contexts" do
    host = Guests::Host.new
    passed_on = Guests.caller(host).passed_on
    passed_on.describe(Awsm::Component::ErrorContext.new("broken")).should eq "host: broken"
  end

  it "include properties" do
    passed_on = Guests.caller.passed_on
    passed_on.exchange_level(7_u32).should eq Ok.new(0_u32)
    passed_on.exchange_level(8_u32).should eq Ok.new(7_u32)
    passed_on.exchange_level(101_u32).should eq Err.new("101 is too high")
  end

  it "include resources" do
    host = Guests::Host.new
    passed_on = Guests.caller(host).passed_on
    passed_on.use_file("first").should eq ["first", "5", "renamed", "7"]
    file = host.files.last
    file.current_name.should eq "renamed"
    file.dropped?.should be_true
  end

  it "pass handles to the host's objects" do
    host = Guests::Host.new
    passed_on = Guests.caller(host).passed_on
    opened = passed_on.open("second").as(Ok).value.as(Guests::Host::File)
    opened.should be host.files.last
    passed_on.open("").should eq Err.new("a file needs a name")

    target = Guests::Host::File.new("target")
    slot = passed_on.merge(opened, Guests::Host::File.new("third"), target)
    slot.label.should eq "target"
    slot.file.should be target
    target.current_name.should eq "second+third"
    passed_on.take(slot).should be target
    passed_on.take(Caller::Test::Kinds::Objects::Slot.new("nothing", target)).should be_nil
    target.dropped?.should be_false

    files = [] of Caller::Test::Kinds::Objects::File
    passed_on.files(Stream(Caller::Test::Kinds::Objects::File).new { |writer| writer.send(target) }).each { |file| files << file }
    files.should eq [target]
    target.current_name.should eq "second+third!"
  end
end

describe "exports" do
  it_passes_values(Guests.implementer.values, Implementer::Exports::Test::Kinds::Values)
  it_transfers(Guests.implementer.transfers, Implementer::Exports::Test::Kinds::Values)

  it "pass error contexts" do
    values = Guests.implementer.values
    values.describe(Awsm::Component::ErrorContext.new("broken")).should eq "guest: broken"
  end

  it "include properties" do
    values = Guests.implementer.values
    values.set_level(9_u32).should eq Ok.new
    values.level.should eq 9
    values.set_level(101_u32).should eq Err.new("101 is too high")
  end

  it "include resources" do
    instance = Guests.implementer
    objects = instance.objects
    file = objects.new_file("first")
    file.name.should eq "first"
    file.size.should eq 5
    file.rename("other")
    file.name.should eq "other"
    file.set_mode(3_u8)
    file.mode.should eq 3
    file.drop
    expect_raises(Awsm::Component::ValueError) { file.name }
    objects.new_file("next").mode.should eq 1
  end

  it "pass handles to the component's resources" do
    instance = Guests.implementer
    objects = instance.objects
    transfers = instance.transfers
    opened = objects.file_open("second").as(Ok).value
    objects.file_open("").should eq Err.new("a file needs a name")
    third = objects.new_file("third")
    target = objects.new_file("target")
    slot = objects.merge([opened, third], target)
    slot.label.should eq "target"
    slot.file.name.should eq "second+third"
    expect_raises(Awsm::Component::ValueError) { target.name }
    document = objects.take(slot).not_nil!
    document.name.should eq "second+third"

    names = [] of String
    transfers.files(Stream.of([document, third])).each { |file| names << file.name }
    names.should eq ["second+third!", "third!"]
    opened.handle.live?.should be_true
  end
end
