module Awsm::Bindings
  # :nodoc:
  # A call of an asynchronous export, with the streams and futures that it
  # provides values for.
  #
  # Crystal has no fibers in WebAssembly. While the component waits for something,
  # the task lets the producers continue whose values were taken. Once the export
  # has returned, the host calls the task again for each event, until all producers
  # are done.
  #
  # Functions that are not asynchronous are not called again. What is left to do
  # when one returns is up to the next task.
  class Task
    # Writes the values for a stream or future that was passed on.
    abstract class Producer
      # Provides values until the other side has to take them. Returns false when
      # there is nothing left to do.
      abstract def produce : Bool

      # Called when values were taken. `result` says how many.
      abstract def taken(result : Int32) : Bool

      # The writing end.
      abstract def handle : Int32
    end

    # What a callback returns to the host.
    private EXIT = 0
    private WAIT = 2

    # A kind of event.
    private SUBTASK = 1

    # What builtins return when something is not complete yet.
    BLOCKED = -1

    # States of a subtask.
    private RETURNED = 2

    @@current : Task?

    @set = 0
    @started = [] of Producer

    # Those that wait until values were taken, by their writing ends. Only these
    # are in the set: one that is about to provide values may wait for something
    # itself, and must not be told about the other side meanwhile. It learns that
    # when it writes.
    @producers = {} of Int32 => Producer

    # Events that nothing waits for so far.
    @events = {} of Int32 => Int32

    # The task that is running, or one that is only there to be taken over by the
    # next one.
    def self.current : self
      @@current ||= new
    end

    # Lets producers start before a function returns that is not asynchronous.
    def self.settle : Nil
      @@current.try(&.start_producers)
    end

    # Runs an export. The block returns its result to the host.
    def self.start(& : Call ->) : Int32
      task = new
      @@current.try { |other| task.take_over(other) }
      @@current = task
      yield Call.new
      task.leave
    end

    # Continues a task after an event.
    def self.resume(event : Int32, waitable : Int32, result : Int32) : Int32
      @@current = task = Memory.pointer(Intrinsics.context_get).as(Void*).as(Task)
      task.handle(event, waitable, result)
      task.leave
    end

    protected def take_over(other : Task) : Nil
      other.start_producers
      @producers = other.@producers
      @producers.each_key { |handle| Intrinsics.waitable_join(handle, set) }
      other.drop_set
    end

    protected def drop_set : Nil
      Intrinsics.waitable_set_drop(@set) unless @set == 0
      @set = 0
    end

    protected def leave : Int32
      start_producers
      @@current = nil
      if @producers.empty?
        drop_set
        return EXIT
      end
      Intrinsics.context_set(Memory.address(Pointer(UInt8).new(object_id)))
      WAIT | set << 4
    end

    # Adds a producer, which starts as soon as the component waits or returns.
    def add(producer : Producer) : Nil
      @started << producer
    end

    # Waits for an imported function that was called with the given status.
    def finish(status : Int32) : Nil
      return if status & 0xf == RETURNED
      subtask = status >> 4
      wait(subtask)
      Intrinsics.subtask_drop(subtask)
    end

    # Waits for a subtask, or a stream or future that is read, and returns the
    # result.
    def wait(waitable : Int32) : Int32
      Intrinsics.waitable_join(waitable, set)
      start_producers
      until result = @events.delete(waitable)
        event = uninitialized StaticArray(Int32, 2)
        kind = Intrinsics.waitable_set_wait(set, event)
        handle(kind, event[0], event[1])
      end
      Intrinsics.waitable_join(waitable, 0)
      result
    end

    protected def handle(event : Int32, waitable : Int32, result : Int32) : Nil
      if producer = @producers.delete(waitable)
        Intrinsics.waitable_join(waitable, 0)
        await(producer) if producer.taken(result)
      elsif event != SUBTASK || result == RETURNED
        @events[waitable] = result
      end
    end

    private def set : Int32
      @set = Intrinsics.waitable_set_new if @set == 0
      @set
    end

    protected def start_producers : Nil
      while producer = @started.shift?
        await(producer) if producer.produce
      end
    end

    private def await(producer : Producer) : Nil
      Intrinsics.waitable_join(producer.handle, set)
      @producers[producer.handle] = producer
    end
  end
end
