class Fiber
  struct Context
    # Where the variables that were saved end. Those of functions that are in memory
    # anyway start at `stack_top`.
    property frames : UInt32 = 0_u32
  end

  class StackPool
    # The size of the stack of a fiber. `-Dfiber_stack=SIZE` changes it.
    private SIZE = {{ (flag?(:fiber_stack) || 256 * 1024).id }}

    # How many stacks are kept for new fibers.
    private KEPT = 16

    # Returns a pooled fiber stack or allocates a new stack of `SIZE` bytes.
    def checkout : Stack
      pop? || Stack.new(Crystal::System::Fiber.allocate_stack(SIZE, @protect), SIZE, reusable: true)
    end

    # Returns *stack* to the pool or schedules it to be freed when the pool is full.
    def release(stack : Stack) : Nil
      # The fiber is still on it, but does not need it any more.
      @deque.size < KEPT ? @deque.push(stack) : Awsm::Bindings::Runtime.free_stack(stack)
    end
  end

  # Yields execution to other runnable fibers and advances event loop turns.
  def self.yield : Nil
    Awsm::Bindings::Runtime::Events.turn
    Fiber.current.enqueue
    Fiber.suspend
  end

  # :nodoc:
  # Initializes the saved WebAssembly stack pointers and resumable state for this fiber.
  def makecontext(stack_ptr, fiber_main) : Nil
    @context.stack_top = @stack.bottom
    @context.frames = @stack.pointer.address.to_u32!
    @context.resumable = 1
  end

  # :nodoc:
  # Goes on with another fiber. This one continues when it is resumed.
  def self.swapcontext(current_context, new_context) : Nil
    current_context.value.resumable = 1
    new_context.value.resumable = 0
    Awsm::Bindings::Runtime.switch
  end

  # :nodoc:
  # Returns a pointer to this fiber's `Context`.
  def awsm_context : Context*
    pointerof(@context)
  end

  # :nodoc:
  # The start and end of the variables that were saved when it was interrupted.
  def saved_part : {UInt32, UInt32}
    {Awsm::Bindings::Runtime.stack_start(self), @context.frames}
  end

  # :nodoc:
  # The start and end of the stack that is in use, while the fiber is not running.
  def stack_part : {UInt32, UInt32}
    {@context.stack_top.address.to_u32!, @stack.bottom.address.to_u32!}
  end
end

# :nodoc:
class Crystal::Scheduler
  # This may need a larger buffer, but does not leave any garbage behind.
  @[NoInline]
  def self.enqueue(fiber : Fiber) : Nil
    Awsm::Bindings::Runtime.uninterrupted { Thread.current.scheduler.enqueue(fiber) }
  end

  # Reschedules to another runnable fiber, aborting if no fiber can make progress.
  protected def reschedule : Nil
    Awsm::Bindings::Runtime.fail_stuck unless awsm_reschedule
  end

  # :nodoc:
  # Lets other fibers run. Returns false if nothing will let this one continue.
  def self.awsm_reschedule : Bool
    Thread.current.scheduler.awsm_reschedule
  end

  # :nodoc:
  # Switches to the next runnable fiber or pauses the runtime if none are ready.
  def awsm_reschedule : Bool
    current = @thread.current_fiber
    fiber = @runnables.shift?
    if fiber.nil?
      # Whoever runs the fibers has to wait.
      current.awsm_context.value.resumable = 1
      return Awsm::Bindings::Runtime.pause
    end
    if fiber != current
      resume(fiber)
    elsif Awsm::Bindings::Runtime.impatient?
      Awsm::Bindings::Runtime.switch
    end
    true
  end

  # :nodoc:
  # Whether another fiber can run.
  def self.awsm_runnable? : Bool
    !Thread.current.scheduler.@runnables.empty?
  end

  # :nodoc:
  # Dequeues and returns the next runnable fiber, or nil if the queue is empty.
  def awsm_next : Fiber?
    @runnables.shift?
  end

  # Switches execution from the current fiber to *fiber*.
  protected def resume(fiber : Fiber) : Nil
    validate_resumable(fiber)
    current, @thread.current_fiber = @thread.current_fiber, fiber
    Fiber.swapcontext(current.awsm_context, fiber.awsm_context)
  end
end

# :nodoc:
module Crystal
  # :nodoc:
  # Initializes a constant or class variable. This is done all over the place, so
  # the initializer is not allowed to wait: otherwise, much more code would have to be
  # prepared for that.
  def self.once(flag : Bool*, initializer : Void*)
    __awsm_once(flag, initializer)
  end

  # :nodoc:
  # Executes the one-time *initializer* guarded by *flag* while fiber switching is disabled.
  @[AlwaysInline]
  def self.awsm_once(flag : Bool*, initializer : Void*) : Nil
    Awsm::Bindings::Runtime.unswitchable do
      Once.exec(flag, &Proc(Nil).new(initializer, Pointer(Void).null))
    end
  end
end

# :nodoc:
# Non-inlined C-ABI wrapper calling `Crystal.awsm_once` for *flag* and *initializer*.
@[NoInline]
fun __awsm_once(flag : Bool*, initializer : Void*) : Nil
  Crystal.awsm_once(flag, initializer)
end

# :nodoc:
# Used by functions that cannot be interrupted, so that garbage is not collected either.
@[NoInline]
fun __awsm_once_uninterrupted(flag : Bool*, initializer : Void*) : Nil
  Awsm::Bindings::Runtime.uninterrupted { __awsm_once(flag, initializer) }
end

# :nodoc:
module Crystal::System::Thread
  # Called by all that has to do with fibers, but the first call is long before anything
  # is interrupted.
  def self.current_thread : ::Thread
    @@current_thread || awsm_first_thread
  end

  # Allocates the initial `Thread` instance without triggering GC interruption.
  @[NoInline]
  private def self.awsm_first_thread : ::Thread
    Awsm::Bindings::Runtime.uninterrupted { @@current_thread ||= ::Thread.new }
  end
end

class Thread
  # :nodoc:
  # Returns this thread's fiber scheduler, initializing it lazily if needed.
  def scheduler : Crystal::Scheduler
    @scheduler || awsm_scheduler
  end

  # Allocates this thread's `Crystal::Scheduler` without triggering GC interruption.
  @[NoInline]
  private def awsm_scheduler : Crystal::Scheduler
    Awsm::Bindings::Runtime.uninterrupted { @scheduler ||= Crystal::Scheduler.new(self) }
  end
end
