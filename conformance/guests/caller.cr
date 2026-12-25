# The guest `caller` of spec/guests in Crystal: passes all calls on to the host.
require "./generated/caller"

alias Values = Caller::Test::Kinds::Values
alias Objects = Caller::Test::Kinds::Objects
alias Transfers = Caller::Test::Kinds::Transfers
alias PassedOn = Caller::Exports::Test::Kinds::PassedOn

class Passer
  include Awsm::Bindings
  include Caller::Guest
  include Caller::Exports::Clock::Guest
  include PassedOn::Guest

  def run(note : Caller::Note) : UInt64
    Caller.log(note)
    Caller::Clock.now
  end

  def now : UInt64
    Caller::Clock.now + 1
  end

  def echo_scalars(value : Values::Scalars) : Values::Scalars
    Values.echo_scalars(value)
  end

  def echo_nested(value : Values::Nested) : Values::Nested
    Values.echo_nested(value)
  end

  def invert(value : Ok(Nil) | Err(Nil)) : Ok(Nil) | Err(Nil)
    Values.invert(value)
  end

  def check(value : Ok(UInt32) | Err(Values::Shape)) : Ok(Nil) | Err(Values::Shape)
    Values.check(value)
  end

  def describe(error : ErrorContext) : String
    Values.describe(error)
  end

  def slow(value : Values::Shape, end_ : UInt32) : Values::Shape?
    Values.slow(value, end_)
  end

  def exchange_level(value : UInt32) : Ok(UInt32) | Err(String)
    before = Values.level
    result = Values.set_level(value)
    result.is_a?(Err) ? result : Ok.new(before)
  end

  def use_file(name : String) : Array(String)
    file = Objects.new_file(name)
    seen = [file.name, file.size.to_s]
    file.rename("renamed")
    file.set_mode(file.mode + 1)
    seen << file.name << file.mode.to_s
    file.drop
    seen
  end

  def open(name : String) : Ok(Objects::File) | Err(String)
    Objects.file_open(name)
  end

  def merge(first : Objects::File, second : Objects::File, target : Objects::File) : Objects::Slot
    Objects.merge([first, second], target)
  end

  def take(slot : Objects::Slot) : Objects::File?
    Objects.take(slot)
  end

  def bytes(data : Stream(UInt8)) : Stream(UInt8)
    Transfers.bytes(data)
  end

  def shapes(items : Stream(Values::Shape)) : Stream(Values::Shape)
    Transfers.shapes(items)
  end

  def files(items : Stream(Objects::File)) : Stream(Objects::File)
    Transfers.files(items)
  end

  def count(ticks : Stream(Nil)) : UInt32
    Transfers.count(ticks)
  end

  def later(value : Future(Values::Shape)) : Future(Ok(Values::Shape) | Err(String))
    Transfers.later(value)
  end

  def signal(before : Future(Nil)) : Future(Nil)
    Transfers.signal(before)
  end
end

PASSER = Passer.new
Caller.implement(PASSER)
Caller::Exports::Clock.implement(PASSER)
PassedOn.implement(PASSER)
