module Awsm::Bindings::Runtime
  # :nodoc:
  # Something that at most one fiber waits for.
  class Signal
    # Lets the fiber go on when it has waited long enough.
    private class Deadline < Timer
      def initialize(@signal : Signal)
        super(Fiber.current)
      end

      def fire : Nil
        @signal.expire
      end
    end

    @fiber : Fiber?
    @expired = false

    # Waits for `#notify`. Returns false if `timeout` was over before.
    def wait(timeout : Time::Span? = nil) : Bool
      wait(timeout) { Runtime.fail_stuck }
    end

    # Yields if nothing will let the fiber continue.
    def wait(timeout : Time::Span?, &) : Bool
      @expired = false
      @fiber = Fiber.current
      deadline = Deadline.new(self).tap(&.add(timeout)) if timeout
      until @fiber.nil?
        next if Crystal::Scheduler.awsm_reschedule
        @fiber = nil
        deadline.try(&.delete)
        yield
      end
      deadline.try(&.delete)
      !@expired
    end

    def notify : Nil
      fiber = @fiber || return
      @fiber = nil
      fiber.enqueue
    end

    protected def expire : Nil
      @expired = true
      notify
    end
  end
end
