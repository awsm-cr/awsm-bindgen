# Passes edge values of every type to `caller` of spec/guests, or its equivalent
# here, and compares what comes back.
require "./generated/driver"

alias PassedOn = Driver::Test::Kinds::PassedOn
alias Values = Driver::Test::Kinds::Values
alias Objects = Driver::Test::Kinds::Objects
alias Shape = Values::Shape

class Checks
  include Awsm::Bindings
  include Driver::Guest

  @count = 0_u32
  @failures = [] of String

  # Whether the reader of a stream left.
  @closed = false

  def check : {UInt32, Array(String)}
    scalars
    compounds
    results
    waiting
    resources
    streams_of_bytes
    streams
    streams_of_resources
    futures
    {@count, @failures}
  end

  private def expect(name : String, actual, expected) : Nil
    @count += 1
    @failures << "#{name}: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
  end

  private def scalars : Nil
    values = [
      Values::Scalars.new(true, Int8::MIN, UInt8::MAX, Int16::MIN, UInt16::MAX, Int32::MIN, UInt32::MAX, Int64::MIN, UInt64::MAX,
        Float32::MAX, Float64::MIN_POSITIVE, '\u{10FFFF}', "naïve \0 \u{1F980}"),
      Values::Scalars.new(false, Int8::MAX, 0_u8, Int16::MAX, 0_u16, Int32::MAX, 0_u32, Int64::MAX, 0_u64,
        -Float32::INFINITY, Float64::INFINITY, '\0', ""),
      Values::Scalars.new(false, -1_i8, 128_u8, -1_i16, 32768_u16, -1, 0x8000_0000_u32, -1_i64, 0x8000_0000_0000_0000_u64,
        1.5_f32, 0.1, '\u{D7FF}', "x" * 100_000),
    ]
    values.each { |value| expect("scalars", PassedOn.echo_scalars(value), value) }

    odd = Values::Scalars.new(false, 0_i8, 0_u8, 0_i16, 0_u16, 0, 0_u32, 0_i64, 0_u64, Float32::NAN, -0.0, '\u{E000}', "")
    back = PassedOn.echo_scalars(odd)
    expect("NaN", back.single.nan?, true)
    expect("negative zero", back.double.sign_bit, -1)
  end

  private def compounds : Nil
    shapes = [
      Shape.none,
      Shape.circle(-2.5),
      Shape.label("round"),
      Shape.tagged({Values::Color::DarkBlue, Values::Access::Read | Values::Access::All_}),
      Shape.tagged({Values::Color::Nil_, Values::Access::None}),
    ]
    outcomes = [Ok.new("fine"), Err.new(shapes[2]), Err.new(shapes[0]), Ok.new("")]
    index = {"warm" => [Values::Color::Red], "none" => [] of Values::Color}
    corners = [Int16::MIN, 0_i16, 1_i16, Int16::MAX]
    digest = Bytes[1, 2, 3, 255]
    full = Values::Nested.new(shapes, Some(UInt32?).new(nil), nil, outcomes, [[1_u16, 2_u16], [] of UInt16, [UInt16::MAX]],
      Bytes.new(70_000, &.to_u8!), index, corners, digest, 5_u32, "first")
    empty = Values::Nested.new([] of Shape, nil, "", [] of Ok(String) | Err(Shape), [] of Array(UInt16), Bytes.empty,
      {} of String => Array(Values::Color), corners, digest, 0_u32, "")
    some = Values::Nested.new(shapes * 500, Some(UInt32?).new(UInt32::MAX), "here", outcomes, [[] of UInt16] * 3, Bytes[0],
      index, corners, digest, UInt32::MAX, "")
    {full, empty, some}.each { |value| expect("nested", PassedOn.echo_nested(value), value) }
  end

  private def results : Nil
    expect("invert ok", PassedOn.invert(Ok.new), Err.new)
    expect("invert error", PassedOn.invert(Err.new), Ok.new)
    expect("check ok", PassedOn.check(Ok.new(1_u32)), Ok.new)
    expect("check error", PassedOn.check(Err.new(Shape.circle(1.0))), Err.new(Shape.circle(1.0)))
    expect("set level", PassedOn.exchange_level(7_u32), Ok.new(0_u32))
    expect("level", PassedOn.exchange_level(8_u32), Ok.new(7_u32))
    expect("level that is too high", PassedOn.exchange_level(101_u32), Err.new("101 is too high"))
    error = ErrorContext.new("broken")
    expect("error context", PassedOn.describe(error), "guest: broken")
    error.drop
  end

  private def waiting : Nil
    expect("async", PassedOn.slow(Shape.label("late"), 1_u32), Shape.label("late"))
    expect("async without result", PassedOn.slow(Shape.none, 0_u32), nil)
  end

  private def resources : Nil
    # Files that were dropped before are the mode of a new one.
    2.times { |i| expect("file #{i}", PassedOn.use_file("first"), ["first", "5", "renamed", (i + 1).to_s]) }
    expect("no file", PassedOn.open(""), Err.new("a file needs a name"))

    first = open("first")
    target = open("target")
    slot = PassedOn.merge(first, open("second"), target)
    expect("given away", target.live?, false)
    expect("lent", first.live?, true)
    expect("handle", first.handle > 0, true)
    expect("label", slot.label, "target")
    expect("merged", slot.file.name, "first+second")
    file = PassedOn.take(slot) || raise "the file is gone"
    file.rename("again")
    expect("size", file.size, 5_u64)
    file.set_mode(UInt8::MAX)
    expect("mode", file.mode, UInt8::MAX)
    expect("nothing", PassedOn.take(Objects::Slot.new("nothing", file)), nil)
    first.drop
    expect("dropped", first.live?, false)
  end

  private def open(name : String) : Objects::File
    case result = PassedOn.open(name)
    in Ok(Objects::File) then result.value
    in Err(String)       then raise result.error
    end
  end

  private def streams_of_bytes : Nil
    sent = 0
    stream = PassedOn.bytes(Stream(UInt8).new { Bytes.new(10_000, 254_u8) if (sent += 1) <= 10 })
    size = 0
    while bytes = stream.read_bytes(3000)
      size += bytes.count(255_u8)
    end
    expect("bytes", size, 100_000)
    expect("no bytes", PassedOn.bytes(Stream.of(Bytes.empty)).read_bytes, nil)
  end

  private def streams : Nil
    shapes = [Shape.circle(1.0), Shape.none, Shape.label("x")]
    read = [] of Shape
    PassedOn.shapes(Stream.of(shapes)).each { |shape| read << shape }
    expect("shapes", read, shapes)

    count = 0
    expect("elements without type", PassedOn.count(Stream(Nil).new { [nil] if (count += 1) <= 3 }), 3_u32)

    stream = PassedOn.shapes(Stream(Shape).new(on_close: -> { @closed = true }) { [Shape.none] })
    expect("first shape", stream.read(1), [Shape.none])
    stream.close
  end

  private def streams_of_resources : Nil
    names = [] of String
    PassedOn.files(Stream.of([open("a"), open("b")])).each do |file|
      names << file.name
      file.drop
    end
    expect("files", names, ["a!", "b!"])
  end

  private def futures : Nil
    later = PassedOn.later(Future(Shape).new { Shape.circle(3.0) })
    expect("future", later.read, Ok.new(Shape.circle(3.0)))
    PassedOn.later(Future(Shape).new { Shape.none }).close
    called = false
    PassedOn.signal(Future(Nil).new { called = true }).read
    expect("signal", called, true)

    # That a stream was closed is an event, which arrives while the component
    # waits. The implementer only passes it on when nothing else calls it.
    100.times { Driver::Test::Driver::Pause.after(Future(Nil).new { }).read unless @closed }
    expect("closed early", @closed, true)
  end
end

Driver.implement(Checks.new)
