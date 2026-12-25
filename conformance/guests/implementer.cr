# The guest `implementer` of spec/guests in Crystal: implements the interfaces with
# as little as possible.
require "./generated/implementer"

alias Values = Implementer::Exports::Test::Kinds::Values
alias Objects = Implementer::Exports::Test::Kinds::Objects
alias Transfers = Implementer::Exports::Test::Kinds::Transfers

class ValuesGuest
  include Awsm::Bindings
  include Values::Guest
  @level = 0_u32

  def echo_scalars(value : Values::Scalars) : Values::Scalars
    value
  end

  def echo_nested(value : Values::Nested) : Values::Nested
    value
  end

  def invert(value : Ok(Nil) | Err(Nil)) : Ok(Nil) | Err(Nil)
    value.is_a?(Ok) ? Err.new : Ok.new
  end

  def check(value : Ok(UInt32) | Err(Values::Shape)) : Ok(Nil) | Err(Values::Shape)
    value.is_a?(Ok) ? Ok.new : value
  end

  def describe(error : ErrorContext) : String
    "guest: #{error.message}"
  end

  def slow(value : Values::Shape, end_ : UInt32) : Values::Shape?
    value if end_ > 0
  end

  def level : UInt32
    @level
  end

  def set_level(value : UInt32) : Ok(Nil) | Err(String)
    return Err.new("#{value} is too high") if value > 100
    @level = value
    Ok.new
  end
end

class MyFile
  include Objects::File

  # The number of files that were dropped is the mode of the next one.
  class_property dropped = 0_u8

  getter name : String
  getter mode : UInt8

  def initialize(@name : String, @mode : UInt8 = 0_u8)
  end

  def rename(name : String) : Nil
    @name = name
  end

  def size : UInt64
    @name.bytesize.to_u64
  end

  def set_mode(value : UInt8) : Nil
    @mode = value
  end

  def drop : Nil
    @@dropped += 1
  end
end

class ObjectsGuest
  include Awsm::Bindings
  include Objects::Guest

  def new_file(name : String) : Objects::File
    MyFile.new(name, MyFile.dropped)
  end

  def file_open(name : String) : Ok(Objects::File) | Err(String)
    return Err.new("a file needs a name") if name.empty?
    Ok(Objects::File).new(MyFile.new(name))
  end

  def merge(files : Array(Objects::File), target : Objects::File) : Objects::Slot
    label = target.name
    target.rename(files.join("+", &.name))
    Objects::Slot.new(label, target)
  end

  def take(slot : Objects::Slot) : Objects::File?
    slot.file unless slot.label == "nothing"
  end
end

class TransfersGuest
  include Awsm::Bindings
  include Transfers::Guest

  def bytes(data : Stream(UInt8)) : Stream(UInt8)
    Stream(UInt8).new(on_close: -> { data.close }) { data.read_bytes.try(&.map { |byte| byte &+ 1 }) }
  end

  def shapes(items : Stream(Values::Shape)) : Stream(Values::Shape)
    Stream(Values::Shape).new(on_close: -> { items.close }) { items.read(1) }
  end

  def files(items : Stream(Objects::File)) : Stream(Objects::File)
    Stream(Objects::File).new(on_close: -> { items.close }) do
      items.read.tap(&.try(&.each { |file| file.rename("#{file.name}!") }))
    end
  end

  def count(ticks : Stream(Nil)) : UInt32
    count = 0_u32
    ticks.each { count += 1 }
    count
  end

  def later(value : Future(Values::Shape)) : Future(Ok(Values::Shape) | Err(String))
    Future(Ok(Values::Shape) | Err(String)).new { Ok.new(value.read).as(Ok(Values::Shape) | Err(String)) }
  end

  def signal(before : Future(Nil)) : Future(Nil)
    Future(Nil).new { before.read }
  end
end

Values.implement(ValuesGuest.new)
Objects.implement(ObjectsGuest.new)
Transfers.implement(TransfersGuest.new)
