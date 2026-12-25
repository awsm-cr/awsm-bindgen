# Programs that start others at some point can be compiled, as long as they do not get
# there. Crystal's standard library lacks these functions for WebAssembly, although it
# has others that raise the same.

# :nodoc:
struct Crystal::System::Process
  def self.prepare_args(*arguments) : NoReturn
    raise NotImplementedError.new("Process.new")
  end

  def self.spawn(*arguments, &) : LibC::PidT
    # The block is for errors, and would never be called.
    yield Errno::ENOSYS, "" if arguments.empty?
    raise NotImplementedError.new("Process.new")
  end
end
