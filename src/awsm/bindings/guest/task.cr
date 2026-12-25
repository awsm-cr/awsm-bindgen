module Awsm::Bindings
  # Raised where a function that is not asynchronous would have to wait for the host,
  # such as for an asynchronous function that it calls, or for a stream.
  #
  # The Component Model does not allow that: only functions that WIT declares as
  # `async` may block. Others can wait for fibers of the component, and
  # for time to pass.
  class WouldBlockError < Exception
    def initialize(message = "a function that is not asynchronous cannot wait for the host: declare it as `async` in WIT")
      super
    end
  end

  # :nodoc:
  # A call of an asynchronous export.
  #
  # Each one has a fiber. While fibers wait for something, the task returns to the
  # host, which calls it again for each event. All fibers of the component may run
  # then, whatever calls they belong to. Only returning the result has to be done by the
  # task itself.
  #
  # Calls of functions that are not asynchronous do not get events. What is left to do
  # when they return is up to the next task.
  class Task
    # What builtins return when something is not complete yet.
    BLOCKED = -1

    # What a callback returns to the host.
    private EXIT  = 0
    private YIELD = 1
    private WAIT  = 2

    # Kinds of events, and none at all.
    private SUBTASK   = 1
    private CANCELLED = 6
    private NONE      = 0

    # The state of a subtask that is complete. Later ones are for cancelled ones.
    RETURNED = 2

    # A fiber that waits for a subtask, or for a stream or future.
    private class Waiter
      getter result : Int32?

      # The task that gets the event.
      property task : Task?

      # Memory that the host writes to although nothing waits any more.
      property abandoned : Call?

      def initialize(@fiber : Fiber | Runtime::Signal, @task : Task?)
      end

      def resolve(@result : Int32) : Nil
        return if @abandoned
        fiber = @fiber
        fiber.is_a?(Fiber) ? fiber.enqueue : fiber.notify
      end
    end

    # The task that the host has called, if any.
    @@current : Task?

    # All that have not ended, as the garbage collector does not know what the host
    # has.
    @@tasks = Set(Task).new

    @@waiters = {} of Int32 => Waiter

    # What is waited for since a function that is not asynchronous, and a set for that.
    @@orphans = [] of Int32
    @@orphan_set = 0

    # Sets up a call when the next timer is due. This is only there if a program needs
    # it.
    class_property timers : Proc(Task, Bool)?

    @set = 0

    # How many events there will be.
    @expected = 0

    @fiber : Fiber?
    @returned = false

    # Whether the fiber of the call can only continue when the task is called.
    @direct = false

    # The fiber of the call, if it has to continue here.
    @displaced : Fiber?

    # A stream by which other tasks wake this one.
    @reader = 0
    @writer = 0
    @listening = false

    # The subtask that ends when the next timer is due.
    @timer = 0
    @timer_time : Time::Instant?

    # Runs an export. The block has to call `#enter` before it returns the result to
    # the host.
    def self.start(&block : Task ->) : Int32
      task = new
      @@tasks << task
      fiber = Fiber.new("export") { Runtime.guard { task.call(block) } }
      task.start(fiber)
    end

    # Continues a task after an event.
    def self.resume(event : Int32, waitable : Int32, result : Int32) : Int32
      task = Memory.pointer(Intrinsics.context_get).as(Void*).as(Task)
      event == NONE ? task.poll : task.handle(event, waitable, result)
      task.run
    end

    protected def start(@fiber : Fiber) : Int32
      fiber.enqueue
      run
    end

    protected def call(block : Task ->) : Nil
      block.call(self)
      @returned = true
    end

    # Runs all fibers that can. Returns what the host has to do next.
    protected def run : Int32
      @@current = self
      adopt
      @displaced.try(&.enqueue)
      @displaced = nil
      loop do
        unless Runtime.run_all
          @@current = nil
          Intrinsics.context_set(Memory.address(Pointer(UInt8).new(object_id)))
          return YIELD
        end
        break unless @@timers.try(&.call(self))
      end
      @@current = nil
      leave
    end

    private def leave : Int32
      if @returned && @expected == 0
        stop_listening
        Intrinsics.waitable_set_drop(@set) unless @set == 0
        @@tasks.delete(self)
        return EXIT
      end
      listen unless @returned || @direct
      Intrinsics.context_set(Memory.address(Pointer(UInt8).new(object_id)))
      WAIT | set << 4
    end

    # Takes over what nothing gets events for.
    private def adopt : Nil
      while waitable = @@orphans.pop?
        waiter = @@waiters[waitable]
        waiter.task = self
        expect(waitable)
      end
    end

    private def set : Int32
      @set = Intrinsics.waitable_set_new if @set == 0
      @set
    end

    protected def expect(waitable : Int32) : Nil
      Intrinsics.waitable_join(waitable, set)
      @expected += 1
    end

    # Waits for an imported function that was called with the given status. `call` has
    # the memory for its parameters and result.
    def self.finish(status : Int32, call : Call?) : Nil
      return if status & 0xf == RETURNED
      subtask = status >> 4
      wait(subtask, call)
      Intrinsics.subtask_drop(subtask)
    end

    # Waits for a subtask, or a stream or future that is read or written, and
    # returns the result.
    def self.wait(waitable : Int32, call : Call?) : Int32
      task = @@current
      fiber = Fiber.current
      waiter = Waiter.new(fiber, task)
      @@waiters[waitable] = waiter
      if task
        task.wait(waitable, fiber)
      else
        @@orphans << waitable
        Runtime::Events.poll = -> { poll }
      end
      until result = waiter.result
        next if Crystal::Scheduler.awsm_reschedule
        waiter.abandoned = call || Call.new
        raise WouldBlockError.new
      end
      result
    end

    # Like `.wait`, but gives up if `timeout` is over or something else notifies `signal`. The
    # block then has to cancel what is waited for, and returns the result of that. The host uses
    # `memory` until then.
    def self.wait_for(waitable : Int32, signal : Runtime::Signal, timeout : Time::Span?, *memory : UInt8*, & : -> Int32) : Int32
      @@waiters[waitable] = waiter = Waiter.new(signal, @@current)
      if task = waiter.task
        task.expect(waitable)
      else
        @@orphans << waitable
        Runtime::Events.poll = -> { poll }
      end
      signal.wait(timeout) do
        # Cancelling could take time, too.
        call = waiter.abandoned = Call.new
        memory.each { |pointer| call.hold(pointer) }
        raise WouldBlockError.new
      end
      waiter.result || begin
        @@waiters.delete(waitable)
        Intrinsics.waitable_join(waitable, 0)
        waiter.task ? waiter.task.try(&.resolved) : @@orphans.delete(waitable)
        yield
      end
    end

    protected def wait(waitable : Int32, fiber : Fiber) : Nil
      expect(waitable)
      @direct = true if fiber == @fiber
    end

    # Finds out without waiting whether there is an event for a function that is not
    # asynchronous.
    private def self.poll : Bool
      return false if @@orphans.empty?
      @@orphan_set = Intrinsics.waitable_set_new if @@orphan_set == 0
      @@orphans.each { |waitable| Intrinsics.waitable_join(waitable, @@orphan_set) }
      event = uninitialized StaticArray(Int32, 2)
      kind = Intrinsics.waitable_set_poll(@@orphan_set, event)
      return false if kind == NONE
      resolve(kind, event[0], event[1])
      true
    end

    # Handles all events that there are.
    protected def poll : Nil
      return if @set == 0
      event = uninitialized StaticArray(Int32, 2)
      while (kind = Intrinsics.waitable_set_poll(@set, event)) != NONE
        handle(kind, event[0], event[1])
      end
    end

    protected def handle(event : Int32, waitable : Int32, result : Int32) : Nil
      # The caller does not need the result any more, but waits until the function
      # returns. This is not about any waitable.
      return if event == CANCELLED
      case waitable
      when @reader
        Intrinsics.waitable_join(waitable, 0)
        @listening = false
      when @timer
        drop_timer unless result < RETURNED
      else
        Task.resolve(event, waitable, result)
      end
    end

    protected def self.resolve(event : Int32, waitable : Int32, result : Int32) : Nil
      return if event == SUBTASK && result < RETURNED
      waiter = @@waiters.delete(waitable) || return
      Intrinsics.waitable_join(waitable, 0)
      waiter.task ? waiter.task.try(&.resolved) : @@orphans.delete(waitable)
      waiter.resolve(result)
      Intrinsics.subtask_drop(waitable) if event == SUBTASK && waiter.abandoned
    end

    protected def resolved : Nil
      @expected -= 1
      @direct = false
    end

    # Makes sure that the fiber of the call runs because the host has called this task,
    # which is what returning a result needs. Other tasks may have let it
    # continue.
    def enter : Nil
      until @@current == self
        @displaced = Fiber.current
        # If it does not listen, it is called anyway.
        Intrinsics.stream_write_unit(@writer, 0, 1) if @listening
        Crystal::Scheduler.awsm_reschedule
      end
    end

    # Lets others wake this task.
    private def listen : Nil
      return if @listening
      if @reader == 0
        ends = Intrinsics.stream_new_unit
        @reader = ends.to_i32!
        @writer = (ends >> 32).to_i32!
      end
      Intrinsics.stream_read_unit(@reader, 0, 1)
      Intrinsics.waitable_join(@reader, set)
      @listening = true
    end

    private def stop_listening : Nil
      return if @reader == 0
      Intrinsics.waitable_join(@reader, 0)
      Intrinsics.stream_cancel_read_unit(@reader) if @listening
      Intrinsics.stream_drop_readable_unit(@reader)
      Intrinsics.stream_drop_writable_unit(@writer)
    end

    # Sees to it that some task is called when the next timer is due. Returns true if
    # that is now.
    def arm : Bool
      time = Runtime::Events.next_time
      time = nil if time && @@tasks.any? { |task| task != self && task.armed_until?(time) }
      return false if time == @timer_time
      cancel_timer unless @timer == 0
      return false unless time
      left = time - Time.instant
      status = left.positive? ? Clock.wait_for(left.total_nanoseconds.to_i64) : RETURNED
      return true if status & 0xf == RETURNED
      @timer = status >> 4
      @timer_time = time
      expect(@timer)
      false
    end

    protected def armed_until?(time : Time::Instant) : Bool
      own = @timer_time
      !own.nil? && own <= time
    end

    private def cancel_timer : Nil
      Intrinsics.waitable_join(@timer, 0)
      Intrinsics.subtask_cancel(@timer)
      drop_timer
    end

    private def drop_timer : Nil
      Intrinsics.waitable_join(@timer, 0)
      Intrinsics.subtask_drop(@timer)
      @expected -= 1
      @timer = 0
      @timer_time = nil
    end

    # Runs something that provides values for a stream or future that is passed on. It
    # starts as soon as the component waits or returns.
    def self.provide(&block : ->) : Nil
      Fiber.new("producer") { Runtime.guard { block.call } }.enqueue
    end

    # Lets producers start before a function returns that is not asynchronous.
    def self.settle : Nil
      Fiber.yield if Crystal::Scheduler.awsm_runnable?
    end

    # Lets fibers of asynchronous functions sleep and wait for sockets. The generated code for a
    # world with such functions uses this, because it needs other functions of the host.
    macro support_timers
      module ::Awsm::Bindings::Runtime::Events
        def self.add(timer : Timer) : Nil
          previous_def
          Task.timers ||= ->(task : Task) { task.arm }
        end
      end

      # Sockets are those of WASI 0.3, too.
      module ::Awsm::Bindings::Runtime
        ASYNCHRONOUS = true
      end
    end
  end
end
