{% skip_file unless flag?(:wasm32) %}

# WASI has no pipes, so `IO.pipe` is one in memory: fibers of the program are all that
# could use it anyway.

module Awsm::Bindings::Runtime
  # :nodoc:
  # Bytes that were written but not read yet.
  class Pipe
    # As much as Linux keeps.
    CAPACITY = 65536

    @bytes = Pointer(UInt8).null
    @start = 0
    @size = 0
    @readable = Signal.new
    @writable = Signal.new
    # Returns true if the read end of this pipe has been closed.
    getter? read_closed = false

    # Returns true if the write end of this pipe has been closed.
    getter? write_closed = false

    # Reads what there is, and waits if that is nothing. Returns 0 at the end, and nil if
    # `timeout` was over before.
    def read(slice : Bytes, timeout : Time::Span?) : Int32?
      return 0 if slice.empty?
      while @size == 0
        return 0 if @write_closed || @read_closed
        return unless @readable.wait(timeout)
      end
      count = Math.min(slice.size, Math.min(@size, CAPACITY - @start))
      (@bytes + @start).copy_to(slice.to_unsafe, count)
      @start = (@start + count) % CAPACITY
      @size -= count
      # An empty one may be kept for long.
      @bytes = Pointer(UInt8).null if @size == 0
      @writable.notify
      count
    end

    # Waits until there is space, and writes as much as fits. Returns 0 if nobody reads,
    # and nil if `timeout` was over before.
    def write(slice : Bytes, timeout : Time::Span?) : Int32?
      return 0 if slice.empty?
      while @size == CAPACITY && !@read_closed && !@write_closed
        return unless @writable.wait(timeout)
      end
      return 0 if @read_closed || @write_closed
      @bytes = GC.malloc_atomic(CAPACITY).as(UInt8*) if @bytes.null?
      offset = (@start + @size) % CAPACITY
      count = Math.min(slice.size, Math.min(CAPACITY - @size, CAPACITY - offset))
      slice.to_unsafe.copy_to(@bytes + offset, count)
      @size += count
      @readable.notify
      count
    end

    # Nothing will be read any more.
    def close_read : Nil
      @read_closed = true
      @size = 0
      @bytes = Pointer(UInt8).null
      wake
    end

    # Nothing will be written any more.
    def close_write : Nil
      @write_closed = true
      wake
    end

    # Wakes any fibers waiting to read from or write to this pipe.
    private def wake : Nil
      @readable.notify
      @writable.notify
    end
  end

  # :nodoc:
  # What is behind a file descriptor that is not one of WASI.
  class PipeEnd
    # What to do with one.
    enum Operation
      Read
      Write
      Close
    end

    # Does that. This is only there if the program makes pipes: otherwise, everything that
    # uses files would have to be prepared for waiting. The number makes sure that no other
    # indirect call looks like this one to `Interruption`.
    class_property handler : Proc(Operation, PipeEnd, IO::FileDescriptor, Bytes, Float32, Int32)?

    # Numbers for descriptors. WASI does not get that far.
    @@last : Int32 = 1 << 30

    # Returns the next synthetic file descriptor number for an in-memory pipe end.
    def self.next_number : Int32
      @@last += 1
    end

    # Returns the two ends of a pipe.
    def self.pair : {IO::FileDescriptor, IO::FileDescriptor}
      @@handler ||= ->(operation : Operation, pipe : PipeEnd, file : IO::FileDescriptor, slice : Bytes, unused : Float32) do
        case operation
        in .read?  then pipe.read(file, slice)
        in .write? then pipe.write(file, slice)
        in .close? then pipe.close(file)
        end
      end
      pipe = Pipe.new
      {IO::FileDescriptor.new(awsm_pipe: PipeEnd.new(pipe, writer: false)), IO::FileDescriptor.new(awsm_pipe: PipeEnd.new(pipe, writer: true))}
    end

    # Creates a pipe end wrapping *pipe* as either the write end (*writer* true) or read end.
    def initialize(@pipe : Pipe, @writer : Bool)
    end

    # Dispatches *operation* on *file* with *slice* through the registered pipe handler.
    def perform(operation : Operation, file : IO::FileDescriptor, slice : Bytes = Bytes.empty) : Int32
      @@handler.try(&.call(operation, self, file, slice, 0_f32)) || 0
    end

    # Reads bytes from the pipe into *slice*, respecting `file.read_timeout`.
    protected def read(file : IO::FileDescriptor, slice : Bytes) : Int32
      raise IO::Error.new("File not open for reading", target: file) if @writer
      count = file.@fd_lock.read { @pipe.read(slice, file.read_timeout) }
      raise IO::TimeoutError.new("Read timed out") unless count
      check_open(file) if count == 0
      count
    end

    # Writes all bytes in *slice* to the pipe, respecting `file.write_timeout`.
    protected def write(file : IO::FileDescriptor, slice : Bytes) : Int32
      raise IO::Error.new("File not open for writing", target: file) unless @writer
      until slice.empty?
        count = file.@fd_lock.write { @pipe.write(slice, file.write_timeout) }
        raise IO::TimeoutError.new("Write timed out") unless count
        if count == 0
          check_open(file)
          raise IO::Error.from_os_error("write", Errno::EPIPE, target: file)
        end
        slice += count
      end
      0
    end

    # Raises `IO::Error` if *file* is already closed.
    private def check_open(file : IO::FileDescriptor) : Nil
      raise IO::Error.new("Closed stream", target: file) if file.closed?
    end

    # Closes this pipe end on *file* while coordinating with its `FdLock`.
    protected def close(file : IO::FileDescriptor) : Int32
      # Fibers that wait have to notice before this one can go on.
      file.@fd_lock.try_close? { abandon }
      0
    end

    # Closes it although something may refer to it, but without waiting.
    def abandon : Nil
      @writer ? @pipe.close_write : @pipe.close_read
    end
  end
end

class IO::FileDescriptor
  # :nodoc:
  # Returns the in-memory `PipeEnd` backing this descriptor, if any.
  getter awsm_pipe : Awsm::Bindings::Runtime::PipeEnd?

  # :nodoc:
  # Creates a file descriptor backed by the in-memory *awsm_pipe*.
  def initialize(*, @awsm_pipe : Awsm::Bindings::Runtime::PipeEnd)
    @volatile_fd = Atomic.new(Awsm::Bindings::Runtime::PipeEnd.next_number)
    @closed = false
    @close_on_finalize = true
  end

  # Closes the descriptor or abandons its in-memory pipe when garbage collected.
  def finalize : Nil
    return if closed? || !close_on_finalize?
    if pipe = @awsm_pipe
      @closed = true
      pipe.abandon
    else
      file_descriptor_close { }
    end
  end
end

# :nodoc:
class Crystal::EventLoop::Wasi
  # Creates a connected pair of in-memory pipe file descriptors.
  def pipe(read_blocking : Bool?, write_blocking : Bool?) : {IO::FileDescriptor, IO::FileDescriptor}
    Awsm::Bindings::Runtime::PipeEnd.pair
  end
end
