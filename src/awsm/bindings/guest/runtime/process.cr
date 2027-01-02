{% skip_file unless flag?(:wasm32) %}

# WASI cannot start processes. Attempts fail like those to start a program that is not
# there, so whatever deals with that works. The program itself is a process with number 1
# that is alone.

# :nodoc:
struct Crystal::System::Process
  # The program itself.
  private SELF = 1

  # Returns the command name from *args* for process error reporting.
  def self.prepare_args(args : Enumerable(String)) : String
    args.first
  end

  # Returns *command* for process error reporting.
  def self.prepare_args(command : String, args : Enumerable(String)?, shell : Bool) : String
    command
  end

  # Yields the reason why nothing was started. Usually, the block raises it.
  def self.spawn(command, shell, env, clear_env, input, output, error, chdir, &) : LibC::PidT
    begin
      yield Errno::ENOSYS, command
    rescue ::File::Error
    end
    fail_start(command)
  end

  # Always fails with `ENOSYS` since WebAssembly cannot replace the current process.
  def self.replace(command, args, shell, env, clear_env, input, output, error, chdir) : NoReturn
    fail_start(command)
  end

  # Raises `File::Error` with `ENOSYS` indicating *command* cannot be executed in WebAssembly.
  private def self.fail_start(command : String) : NoReturn
    raise ::File::Error.from_os_error("Error executing process, as WebAssembly has none", Errno::ENOSYS, file: command)
  end

  # Terminates the WASI process with exit *status* (an `Int32` or `Process::Status`).
  def self.exit(status) : NoReturn
    LibC.exit(status) if status.is_a?(Int32)
    if signal = status.exit_signal?
      signal(SELF, signal.value)
      LibC.exit(128 + signal.value)
    end
    LibC.exit(status.exit_code)
  end

  # Returns the process group ID of the current process (`SELF`).
  def self.pgid : Int32
    SELF
  end

  # Returns the process group ID for *pid*, raising `ESRCH` if *pid* is not `SELF`.
  def self.pgid(pid) : Int32
    check("getpgid", pid)
    SELF
  end

  # Linux says 0, too, if the parent is outside of the container.
  def self.ppid : Int32
    0
  end

  # Returns true only when *pid* matches the current process (`SELF`).
  def self.exists?(pid) : Bool
    pid == SELF
  end

  # Delivers *signal* to *pid* (or the current process group when *pid* is 0).
  def self.signal(pid, signal) : Nil
    # 0 is the group of the program.
    check("kill", pid) unless pid == 0
    Signal.awsm_send(::Signal.new(signal.to_i32))
  end

  # Raises `ESRCH` for *function* if *pid* does not exist.
  private def self.check(function : String, pid) : Nil
    raise RuntimeError.from_os_error(function, Errno::ESRCH) unless exists?(pid)
  end

  # Registers *handler* to run on `Signal::INT`.
  @[Deprecated("Use `#on_terminate` instead")]
  def self.on_interrupt(&handler : ->) : Nil
    ::Signal::INT.trap { handler.call }
  end

  # Registers *handler* to run with the exit reason on `INT`, `HUP`, or `TERM`.
  def self.on_terminate(&handler : ::Process::ExitReason ->) : Nil
    {::Signal::INT, ::Signal::HUP, ::Signal::TERM}.each do |signal|
      signal.trap { handler.call(::Process::Status[signal].exit_reason) }
    end
  end

  # Ignores `Signal::INT`.
  def self.ignore_interrupts! : Nil
    ::Signal::INT.ignore
  end

  # Restores default handling for `Signal::INT`.
  def self.restore_interrupts! : Nil
    ::Signal::INT.reset
  end

  # WASI does not say how much of the time the program was running.
  def self.times : ::Process::Tms
    LibC.clock_gettime(LibC::CLOCK_MONOTONIC, out time)
    ::Process::Tms.new(time.tv_sec.to_f64 + time.tv_nsec / 1e9, 0.0, 0.0, 0.0)
  end

  # Always raises `ENOSYS` since WASI does not support `chroot`.
  def self.chroot(path) : Nil
    raise RuntimeError.from_os_error("Failed to chroot", Errno::ENOSYS)
  end
end

class Process
  # Nothing is opened for a process that will not start. `File::NULL` does not exist.
  private def stdio_to_fd(stdio : Stdio, for standard : IO::FileDescriptor) : IO::FileDescriptor
    standard
  end

  # Returns *standard* unchanged since `Process.exec` cannot start a process in WASI.
  private def self.exec_stdio_to_fd(stdio : ExecStdio, for standard : IO::FileDescriptor) : IO::FileDescriptor
    standard
  end
end

# Crystal's standard library lacks these for WebAssembly.
class Process::Status
  # :nodoc:
  # Returns the terminating `Signal`, or nil if the process exited normally.
  def exit_signal? : Signal?
    code = signal_code
    Signal.new(code) unless code.zero?
  end

  # :nodoc:
  # Returns the terminating `Signal` for this status.
  def exit_signal : Signal
    Signal.new(signal_code)
  end

  # :nodoc:
  # Maps the terminating signal to a `Process::ExitReason`.
  def exit_reason : ExitReason
    case exit_signal?
    when nil                    then ExitReason::Normal
    when .abrt?, .kill?, .quit? then ExitReason::Aborted
    when .hup?                  then ExitReason::TerminalDisconnected
    when .term?                 then ExitReason::SessionEnded
    when .int?                  then ExitReason::Interrupted
    when .trap?                 then ExitReason::Breakpoint
    when .segv?                 then ExitReason::AccessViolation
    when .bus?                  then ExitReason::BadMemoryAccess
    when .ill?                  then ExitReason::BadInstruction
    when .fpe?                  then ExitReason::FloatException
    else                             ExitReason::Signal
    end
  end
end
