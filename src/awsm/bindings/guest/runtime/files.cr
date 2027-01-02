{% skip_file unless flag?(:wasm32) %}

# Crystal's standard library can use files in WebAssembly, but not open or delete them,
# although the C library has these functions. It also has wrong constants for finding out
# whether there is a file.

lib LibC
  fun utimensat(fd : Int, path : Char*, times : Timespec[2], flag : Int) : Int
end

# :nodoc:
class Crystal::EventLoop::Wasi
  # Opens *path* with *flags* and *permissions* via `LibC.open`, returning the handle and blocking flag or an `Errno`.
  def open(path : String, flags : Int32, permissions : File::Permissions, blocking : Bool?) : {System::FileDescriptor::Handle, Bool} | Errno
    descriptor = LibC.open(path.check_no_null_byte, flags, permissions)
    descriptor == -1 ? Errno.value : {descriptor, true}
  end
end

# :nodoc:
module Crystal::System::File
  # The current directory.
  private CURRENT = -2

  # Checks whether *path* is accessible with *mode* using WASI-compatible `faccessat` flags.
  private def self.accessible?(path, mode, *, follow_symlinks = true)
    path.check_no_null_byte
    unless follow_symlinks
      return false if LibC.lstat(path, out information) == -1
      return true if information.st_mode & LibC::S_IFMT == LibC::S_IFLNK
    end
    access = case mode
             when LibC::R_OK then 4
             when LibC::W_OK then 2
             when LibC::X_OK then 1
             else                 0
             end
    LibC.faccessat(CURRENT, path, access, 0) == 0
  end

  # Sets the access (*atime*) and modification (*mtime*) timestamps of *filename*.
  def self.utime(atime : ::Time, mtime : ::Time, filename : String) : Nil
    times = StaticArray[Crystal::System::Time.to_timespec(atime), Crystal::System::Time.to_timespec(mtime)]
    return if LibC.utimensat(CURRENT, filename.check_no_null_byte, times, 0) == 0
    raise ::File::Error.from_errno("Error setting time on file", file: filename)
  end

  # Unlinks *path*, optionally raising if the file does not exist when *raise_on_missing* is true.
  def self.delete(path : String, *, raise_on_missing : Bool) : Bool
    return true unless LibC.unlink(path.check_no_null_byte) == -1
    return false if !raise_on_missing && ::File::NotFoundError.os_error?(Errno.value)
    raise ::File::Error.from_errno("Error deleting file", file: path)
  end
end

# :nodoc:
struct Crystal::FdLock
  # :nodoc:
  # Files and the console never let other fibers run: WASI has only calls that return
  # when they are done. So nothing is ever locked. If it were, all functions that read or
  # write something would have to be interruptible.
  @[AlwaysInline]
  def awsm_check : Nil
    awsm_fail if closed?
  end

  # Raises `IO::Error` for operations attempted on a closed file descriptor.
  @[NoInline]
  private def awsm_fail : NoReturn
    raise IO::Error.new("Closed")
  end

  # :nodoc:
  # Closes it, unless something refers to it. Returns false if it was closed already.
  def awsm_close? : Bool
    return false if closed?
    @m.set(CLOSED)
    true
  end
end

class IO::FileDescriptor
  # Reads directly into *slice* from an in-memory pipe or the underlying WASI descriptor.
  private def unbuffered_read(slice : Bytes) : Int32
    if pipe = @awsm_pipe
      return pipe.perform(:read, self, slice)
    end
    @fd_lock.awsm_check
    system_read(slice)
  end

  # Writes *slice* directly to an in-memory pipe or the underlying WASI descriptor.
  private def unbuffered_write(slice : Bytes) : Nil
    if pipe = @awsm_pipe
      pipe.perform(:write, self, slice)
      return
    end
    @fd_lock.awsm_check
    until slice.empty?
      slice += system_write(slice)
    end
  rescue error : IO::Error
    raise error unless error.os_error == Errno::EPIPE && exit_on_broken_pipe?
    LibC.exit 141
  end

  # Closes the in-memory pipe or underlying WASI descriptor.
  private def unbuffered_close : Nil
    return if @closed
    @closed = true
    if pipe = @awsm_pipe
      pipe.perform(:close, self)
      return
    end
    event_loop.close(self) if @fd_lock.awsm_close?
  end
end

# :nodoc:
module Crystal::System::FileDescriptor
  # The one of the standard library calls itself.
  def self.fcntl(fd, cmd, arg = 0)
    result = LibC.fcntl(fd, cmd, arg)
    raise IO::Error.from_errno("fcntl() failed") if result == -1
    result
  end

  # What a program can find out about a pipe is what is always true in WASI: other
  # programs would not get it.
  private def system_fcntl(cmd, arg = 0)
    return cmd == LibC::F_GETFD ? LibC::FD_CLOEXEC.to_i32 : 0 if awsm_pipe
    FileDescriptor.fcntl(fd, cmd, arg)
  end

  # Returns true if *fd* is in blocking mode.
  def self.get_blocking(fd : Handle)
    fcntl(fd, LibC::F_GETFL) & LibC::O_NONBLOCK == 0
  end

  # Sets the blocking mode of *fd* to *value*.
  def self.set_blocking(fd : Handle, value : Bool)
    flags = fcntl(fd, LibC::F_GETFL)
    fcntl(fd, LibC::F_SETFL, value ? flags & ~LibC::O_NONBLOCK.to_i32 : flags | LibC::O_NONBLOCK)
  end
end
