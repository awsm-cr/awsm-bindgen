module Awsm::Bindings::Runtime
  # :nodoc:
  # A fiber that waits until some time.
  class Timer
    include Crystal::EventLoop::Event

    getter time = Time::Instant.new(0, 0)
    @action : Channel::TimeoutAction?

    def initialize(@fiber : Fiber)
    end

    def add(timeout : Time::Span, timeout_select_action : Channel::TimeoutAction? = nil) : Nil
      @time = Time.instant + timeout
      @action = timeout_select_action
      Events.add(self)
    end

    def add(timeout : Nil) : Nil
    end

    def free : Nil
      delete
    end

    def delete : Nil
      Events.delete(self)
    end

    # Lets the fiber run.
    def fire : Nil
      if action = @action
        @action = nil
        action.time_expired(@fiber)
      else
        @fiber.enqueue
      end
    end
  end

  # :nodoc:
  # What fibers wait for except each other.
  module Events
    # Timers by time.
    @@timers : Array(Timer)?

    # Looks for events of the component model, if anything waits for some. Returns
    # whether there was one.
    class_property poll : Proc(Bool)?

    private def self.timers : Array(Timer)
      @@timers ||= [] of Timer
    end

    def self.add(timer : Timer) : Nil
      # Later ones for the same time come after those that are there.
      index = timers.bsearch_index { |other| other.time > timer.time } || timers.size
      timers.insert(index, timer)
    end

    def self.delete(timer : Timer) : Nil
      timers.delete(timer)
    end

    # When the next timer is due.
    def self.next_time : Time::Instant?
      timers.first?.try(&.time)
    end

    # Lets fibers run whose time has come. Returns whether there are any.
    def self.fire : Bool
      return false if timers.empty?
      now = Time.instant
      fired = false
      while (timer = timers.first?) && timer.time <= now
        timers.shift
        timer.fire
        fired = true
      end
      fired
    end

    # Waits until some fiber can run. Returns false if that will not happen.
    def self.wait : Bool
      return true if fire || @@poll.try(&.call)
      time = next_time || return false
      duration = time - Time.instant
      Crystal::System::Thread.sleep(duration) if duration.positive?
      true
    end
  end
end

# :nodoc:
class Crystal::EventLoop::Wasi
  def run(blocking : Bool) : Bool
    Awsm::Bindings::Runtime::Events.fire
  end

  def interrupt : Nil
  end

  def sleep(duration : ::Time::Span) : Nil
    Awsm::Bindings::Runtime::Timer.new(::Fiber.current).add(duration)
    ::Fiber.suspend
  end

  def create_resume_event(fiber : ::Fiber) : Crystal::EventLoop::Event
    Awsm::Bindings::Runtime::Timer.new(fiber)
  end

  def create_timeout_event(fiber : ::Fiber) : Crystal::EventLoop::Event
    Awsm::Bindings::Runtime::Timer.new(fiber)
  end
end
