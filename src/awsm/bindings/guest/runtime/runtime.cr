lib LibC
  fun abort : NoReturn
  $__stack_high : UInt8
end

module Awsm::Bindings
  # :nodoc:
  # What is between the host and the code of a component.
  #
  # Here everything can be interrupted (see `Machine`). A fiber runs until it waits for
  # something, or until garbage has to be collected. Either way, its functions are
  # left, and their variables are put into memory. So there is only this module on
  # the stack of WebAssembly whenever another fiber runs.
  module Runtime
    # What has to be left of a stack for functions to be called. Saved variables are at
    # the other end.
    private RESERVE = 1024_u32

    # Addresses below are not used, so that null is not one of a variable.
    private MAIN_STACK_START = 16_u32

    # Whether the running function can be interrupted. This is only so while functions of
    # the program run: what is here calls others, too, but does not look whether these
    # were interrupted.
    class_property? interruptible = false

    # Whether it was interrupted because of garbage.
    class_setter collecting = false

    # Whether something is running that must not wait.
    @@unswitchable = 0

    # Whether there is another fiber to continue with. It is the current one then.
    @@switched = false

    # Whether the main fiber waits for something that will not happen.
    @@stuck = false

    @@finalizer : Fiber?
    @@freed_stack = uninitialized Void*

    # Runs the block for a call from the host, by the main fiber. It is repeated after
    # each interruption, so it must only call a function. An exception that nothing
    # rescues ends the instance.
    @[AlwaysInline]
    def self.enter(& : -> T) : T forall T
      __awsm_boundary
      outer = start
      begin
        loop do
          result = yield
          if Machine.interrupted?
            @@interruptible = false
            Machine.state = 0
            clear_stack(Machine.stack_pointer, Machine.frames) if continue_main(Machine.stack_pointer)
            Machine.continue
          else
            finish(outer)
            return result
          end
        end
      rescue error
        @@interruptible = false
        fail(error)
      end
    end

    # Prepares for the main fiber. Returns whether something was running already, and
    # whether it could be interrupted: the host calls destructors while a function of
    # the component drops a resource. Those cannot be interrupted.
    private def self.start : {Bool, Bool}
      outer = {@@inside, @@interruptible}
      @@interruptible = false
      unless @@inside
        @@inside = true
        Machine.frames = MAIN_STACK_START
        Machine.limit = MAIN_STACK_START &+ RESERVE
        if thread = Thread.current?
          thread.current_fiber = thread.main_fiber
        end
        @@interruptible = true
      end
      outer
    end

    # Whether the host called something that has not returned yet.
    @@inside = false

    # Restores the outer `{inside, interruptible}` state after leaving `.enter`.
    private def self.finish(outer : {Bool, Bool}) : Nil
      @@inside, @@interruptible = outer
    end

    # Runs the block for a fiber. It is no use to continue without it.
    def self.guard(& : ->) : Nil
      yield
    rescue error
      fail(error)
    end

    # Runs the block, which must not be interrupted. This is for functions that the
    # host may call while others are not complete, for example.
    @[AlwaysInline]
    def self.uninterrupted(& : -> T) : T forall T
      __awsm_quiet
      @@interruptible, interruptible = false, @@interruptible
      begin
        yield
      ensure
        @@interruptible = interruptible
      end
    end

    # Prints an unhandled *error* to stderr and aborts the WebAssembly instance.
    @[NoInline]
    private def self.fail(error : Exception) : NoReturn
      @@interruptible = false
      Crystal::System.print_error "Unhandled exception: %s\n", error.inspect_with_backtrace
      LibC.abort
    end

    # The other end of the stack of the main fiber.
    def self.main_stack_end : Void*
      pointerof(LibC.__stack_high).as(Void*)
    end

    # Where the variables of a fiber are saved.
    def self.stack_start(fiber : Fiber) : UInt32
      start = fiber.@stack.pointer.address.to_u32!
      start == 0 ? MAIN_STACK_START : start
    end

    # Lets the main fiber continue where it was interrupted, as soon as possible. Returns
    # whether garbage was collected.
    @[NoInline]
    private def self.continue_main(stack_top : UInt32) : Bool
      __awsm_boundary
      main = Thread.current.main_fiber
      pause_machine(main, stack_top)
      collecting = @@collecting
      after_interruption
      run_until(main) unless collecting
      resume_machine(main)
      collecting
    end

    # `stack_top` is where the stack was when the functions were left. What the callers of
    # this have below must not count as part of it: there is only what was left behind
    # by other functions, and that would keep garbage alive.
    private def self.pause_machine(fiber : Fiber, stack_top : UInt32) : Nil
      @@interruptible = false
      # An exception may have left that behind, but what held it would not have been
      # interrupted.
      Machine.held = 0
      # What runs next has another stack.
      Machine.limit = 0_u32
      fiber.awsm_context.value.frames = Machine.frames
      fiber.awsm_context.value.stack_top = Pointer(Void).new(stack_top.to_u64!)
    end

    # Restores `Machine` frame and stack-limit globals for *fiber* and re-enables interruption.
    private def self.resume_machine(fiber : Fiber) : Nil
      Machine.frames = fiber.awsm_context.value.frames
      Machine.limit = stack_start(fiber) &+ RESERVE
      @@interruptible = true
    end

    # Runs other fibers until it is the turn of the given one.
    private def self.run_until(main : Fiber) : Nil
      __awsm_boundary
      loop do
        if @@switched
          @@switched = false
          return if (fiber = Fiber.current) == main
          run(fiber)
        elsif fiber = Thread.current.scheduler.awsm_next
          select_fiber(fiber)
        elsif !Events.wait
          # There is nothing to wait for.
          @@stuck = true
          main.awsm_context.value.resumable = 0
          return Thread.current.current_fiber = main
        end
      end
    end

    # Whether fibers run that have to be interrupted when it is the host's turn.
    @@hosted = false

    # Whether it is the host's turn.
    def self.impatient? : Bool
      @@hosted && Events.turns <= 0
    end

    # Runs all fibers until they wait for something, for a call from the host
    # that the main fiber has nothing to do with. Returns false if they would go on, but
    # it is the host's turn.
    def self.run_all : Bool
      __awsm_boundary
      @@inside = true
      Events.turns = Events::PATIENCE
      main = Thread.current.main_fiber
      main.awsm_context.value.frames = MAIN_STACK_START
      main.awsm_context.value.stack_top = main_stack_end
      loop do
        if @@switched
          @@switched = false
          if Events.turns <= 0
            fiber = Fiber.current
            fiber.awsm_context.value.resumable = 1
            fiber.enqueue
            break
          end
          @@hosted = true
          run(Fiber.current)
          @@hosted = false
        elsif fiber = Thread.current.scheduler.awsm_next
          select_fiber(fiber)
        elsif !Events.fire
          break
        end
      end
      Thread.current.current_fiber = main
      @@inside = false
      Events.turns > 0
    end

    # Makes a fiber the next one to run.
    private def self.select_fiber(fiber : Fiber) : Nil
      fiber.awsm_context.value.resumable = 0
      Thread.current.current_fiber = fiber
      @@switched = true
    end

    # Runs a fiber until it waits or ends.
    @[NoInline]
    private def self.run(fiber : Fiber) : Nil
      __awsm_boundary
      stack_pointer = Machine.stack_pointer
      loop do
        resume_machine(fiber)
        Machine.stack_pointer = fiber.awsm_context.value.stack_top.address.to_u32!
        Machine.continue unless Machine.frames == stack_start(fiber)
        run_fiber(fiber)
        stack_top = Machine.stack_pointer
        Machine.state = 0
        pause_machine(fiber, stack_top)
        Machine.stack_pointer = stack_pointer
        collecting = @@collecting
        after_interruption
        break unless collecting
      end
    end

    # The first function of a fiber.
    @[NoInline]
    private def self.run_fiber(fiber : Fiber) : Nil
      fiber.run
    end

    # Collects garbage if that is why everything was interrupted.
    private def self.after_interruption : Nil
      __awsm_boundary
      unless @@freed_stack.null?
        LibC.free(@@freed_stack)
        @@freed_stack = Pointer(Void).null
      end
      return unless @@collecting
      @@collecting = false
      Collector.run
      Fiber.unsafe_each { |fiber| clear_stack(fiber) }
      run_finalizers if Collector.finalizers?
    end

    # How much of an unused stack is cleared.
    private CLEARED = 8192_u32

    # Functions do not always write to all of their part of the stack before they are
    # interrupted. What others left there would look like references. The main fiber does
    # this itself, as this very code uses the same stack.
    private def self.clear_stack(fiber : Fiber) : Nil
      return if fiber.dead? || fiber == Thread.current.main_fiber
      clear_stack(fiber.awsm_context.value.stack_top.address.to_u32!, fiber.awsm_context.value.frames)
    end

    # `limit` is where saved variables end.
    @[NoInline]
    private def self.clear_stack(stack_top : UInt32, limit : UInt32) : Nil
      size = Math.min(CLEARED, stack_top &- limit)
      Pointer(UInt8).new((stack_top &- size).to_u64!).clear(size)
    end

    # Finalizers have a fiber of their own. The one that was interrupted goes on
    # afterwards.
    private def self.run_finalizers : Nil
      __awsm_boundary
      return if @@finalizing
      @@finalizing = true
      current = Fiber.current
      held = @@unswitchable
      @@unswitchable = 0
      fiber = @@finalizer ||= Fiber.new("finalizers") do
        loop do
          Collector.finalize
          @@finalizing = false
          Runtime.pause
        end
      end
      Thread.current.current_fiber = fiber
      fiber.awsm_context.value.resumable = 0
      run(fiber)
      if @@switched
        # A finalizer let another one go first.
        @@switched = false
        Fiber.current.enqueue
      end
      Thread.current.current_fiber = current
      @@unswitchable = held
    end

    @@finalizing = false

    # Lets the fiber run that is the current one now.
    def self.switch : Nil
      check_switchable
      @@switched = true
      __awsm_switch
    end

    # Interrupts the current fiber until it is resumed. Returns false if that will not
    # happen.
    def self.pause : Bool
      check_switchable
      __awsm_switch
      return true unless @@stuck
      @@stuck = false
      false
    end

    # Aborts with a diagnostic if fiber switching is currently disallowed.
    private def self.check_switchable : Nil
      return if @@interruptible && @@unswitchable == 0
      what = @@unswitchable > 0 ? "a constant or class variable is initialized" : "a resource is dropped"
      Crystal::System.print_error "A fiber cannot wait while %s\n", what
      LibC.abort
    end

    # Continuing would do harm: whatever the fiber waited for has not happened.
    def self.fail_stuck : NoReturn
      Crystal::System.print_error "All fibers wait, and nothing can wake them: functions that are not asynchronous can only wait for other fibers and for time to pass\n"
      LibC.abort
    end

    # Yields while no other fiber can run.
    def self.unswitchable(&) : Nil
      @@unswitchable &+= 1
      begin
        yield
      ensure
        @@unswitchable &-= 1
      end
    end

    # Frees the stack of the current fiber as soon as it is not running any more.
    def self.free_stack(stack : Fiber::Stack) : Nil
      @@freed_stack = stack.pointer
    end
  end
end
