# What `caller` of spec/guests and `driver` need besides `implementer`.
require "./generated/environment"

class Stand
  include Environment::Guest
  include Environment::Exports::Clock::Guest
  include Environment::Exports::Test::Driver::Pause::Guest

  def log(note : Environment::Note) : Nil
    STDERR.puts note.text
  end

  def now : UInt64
    41_u64
  end

  def after(before : Awsm::Bindings::Future(Nil)) : Awsm::Bindings::Future(Nil)
    Awsm::Bindings::Future(Nil).new { before.read }
  end

  def milliseconds(count : UInt32) : UInt32
    sleep count.milliseconds
    count
  end
end

STAND = Stand.new
Environment.implement(STAND)
Environment::Exports::Clock.implement(STAND)
Environment::Exports::Test::Driver::Pause.implement(STAND)
