{% skip_file unless flag?(:wasm32) %}

# Hosts do not send signals to components, but a program can send them to itself. For
# everything else, handlers are only stored.

lib LibC
  # Those of the C library of the WASI SDK, which are those of Linux.
  SIGHUP    =  1
  SIGINT    =  2
  SIGQUIT   =  3
  SIGILL    =  4
  SIGTRAP   =  5
  SIGABRT   =  6
  SIGIOT    =  6
  SIGBUS    =  7
  SIGFPE    =  8
  SIGKILL   =  9
  SIGUSR1   = 10
  SIGSEGV   = 11
  SIGUSR2   = 12
  SIGPIPE   = 13
  SIGALRM   = 14
  SIGTERM   = 15
  SIGCHLD   = 17
  SIGCONT   = 18
  SIGSTOP   = 19
  SIGTSTP   = 20
  SIGTTIN   = 21
  SIGTTOU   = 22
  SIGURG    = 23
  SIGXCPU   = 24
  SIGXFSZ   = 25
  SIGVTALRM = 26
  SIGWINCH  = 28
  SIGIO     = 29
  SIGSYS    = 31
end

require "signal"

# :nodoc:
module Crystal::System::Signal
  # Callback invoked when a trapped signal is delivered.
  alias Handler = ::Signal ->

  # Nil stands for ignoring the signal.
  @@handlers = {} of ::Signal => Handler?

  # Installs *handler* for *signal*.
  def self.trap(signal, handler) : Nil
    change(signal)
    @@handlers[signal] = handler
  end

  # Returns the installed handler for *signal*, or nil if ignored or default.
  def self.trap_handler?(signal) : Handler?
    @@handlers[signal]?
  end

  # Sets the handler for `Signal::CHLD`.
  def self.child_handler=(handler : Handler) : Handler
    @@handlers[::Signal::CHLD] = handler
  end

  # Returns the handler for `Signal::CHLD`, if any.
  def self.child_handler : Handler?
    @@handlers[::Signal::CHLD]?
  end

  # Restores default handling for *signal*.
  def self.reset(signal) : Nil
    change(signal)
    @@handlers.delete(signal)
  end

  # Configures *signal* to be ignored.
  def self.ignore(signal) : Nil
    change(signal)
    @@handlers[signal] = nil
  end

  # Validates that *signal* is neither `KILL` nor `STOP`, raising `EINVAL` otherwise.
  private def self.change(signal) : Nil
    raise RuntimeError.from_os_error("sigaction", Errno::EINVAL) if signal.kill? || signal.stop?
  end

  # Does what a process does that gets the signal.
  def self.awsm_send(signal : ::Signal) : Nil
    if handler = @@handlers[signal]?
      ::spawn { run(handler, signal) }
    elsif !@@handlers.has_key?(signal)
      default(signal)
    end
  end

  # Executes *handler* for *signal*, exiting with status 1 on unhandled exceptions.
  private def self.run(handler : Handler, signal : ::Signal) : Nil
    handler.call(signal)
  rescue error
    Crystal::System.print_exception "Unhandled exception while processing handler for #{signal}", error
    LibC.exit(1)
  end

  # Performs the default disposition for *signal* when no handler is registered.
  private def self.default(signal : ::Signal) : Nil
    case signal
    when .chld?, .cont?, .urg?, .winch?
      # Ignored.
    when .stop?, .tstp?, .ttin?, .ttou?
      # Nothing could let the program continue.
      raise RuntimeError.from_os_error("kill", Errno::ENOSYS)
    else
      LibC.exit(128 + signal.value)
    end
  end
end
