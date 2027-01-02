module Awsm::Bindings::Runtime
  # :nodoc:
  # A fiber that waits until some time.
  class Timer
    include Crystal::EventLoop::Event

    # Returns the monotonic instant at which this timer expires.
    getter time = Time::Instant.new(0, 0)
    @action : Channel::TimeoutAction?

    # Creates a timer event associated with *fiber*.
    def initialize(@fiber : Fiber)
    end

    # Schedules this timer to expire after *timeout*, optionally notifying *timeout_select_action*.
    def add(timeout : Time::Span, timeout_select_action : Channel::TimeoutAction? = nil) : Nil
      @time = Time.instant + timeout
      @action = timeout_select_action
      Events.add(self)
    end

    # No-op overload when *timeout* is nil.
    def add(timeout : Nil) : Nil
    end

    # Releases the timer by removing it from the active timer queue.
    def free : Nil
      delete
    end

    # Removes this timer from the active timer queue.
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

    # Looks for what else the host has, and waits for that at most as long as it is told.
    # Returns false at once if nothing waits for anything. This is only there if a program
    # needs it.
    class_property source : Proc(Time::Span?, Bool)?

    # How often fibers may let others go first before it is the host's turn.
    PATIENCE = 256

    # How many of these are left.
    class_property turns = PATIENCE

    # Is told when a fiber lets others go first. Fibers that never do anything else do
    # not keep others from noticing that what they wait for has happened.
    def self.turn : Nil
      @@turns = @@turns &- 1
      return unless @@turns & 15 == 0
      fire
      @@poll.try(&.call)
      @@source.try(&.call(Time::Span.zero))
    end

    # Lazily initializes and returns the sorted array of active timers.
    private def self.timers : Array(Timer)
      @@timers ||= [] of Timer
    end

    # Inserts *timer* into the active timer queue in expiration order.
    def self.add(timer : Timer) : Nil
      # Later ones for the same time come after those that are there.
      index = timers.bsearch_index { |other| other.time > timer.time } || timers.size
      timers.insert(index, timer)
    end

    # Removes *timer* from the active timer queue.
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
      duration = next_time.try { |time| time - Time.instant }
      return true if @@source.try(&.call(duration))
      return false unless duration
      Crystal::System::Thread.sleep(duration) if duration.positive?
      true
    end
  end
end

# :nodoc:
class Crystal::EventLoop::Wasi
  # Fires any expired timers and returns whether at least one fired.
  def run(blocking : Bool) : Bool
    Awsm::Bindings::Runtime::Events.fire
  end

  # No-op on single-threaded WASI event loops.
  def interrupt : Nil
  end

  # Suspends the current fiber for *duration*.
  def sleep(duration : ::Time::Span) : Nil
    Awsm::Bindings::Runtime::Timer.new(::Fiber.current).add(duration)
    ::Fiber.suspend
  end

  # Creates a timer event used to resume *fiber*.
  def create_resume_event(fiber : ::Fiber) : Crystal::EventLoop::Event
    Awsm::Bindings::Runtime::Timer.new(fiber)
  end

  # Creates a timer event used for channel select timeouts on *fiber*.
  def create_timeout_event(fiber : ::Fiber) : Crystal::EventLoop::Event
    Awsm::Bindings::Runtime::Timer.new(fiber)
  end
end
