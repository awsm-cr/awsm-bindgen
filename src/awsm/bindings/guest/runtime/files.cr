# Crystal's standard library can use files in WebAssembly, but not open or delete them,
# although the C library has these functions. It also has wrong constants for finding out
# whether there is a file.

lib LibC
  fun utimensat(fd : Int, path : Char*, times : Timespec[2], flag : Int) : Int
end

# :nodoc:
class Crystal::EventLoop::Wasi
  def open(path : String, flags : Int32, permissions : File::Permissions, blocking : Bool?) : {System::FileDescriptor::Handle, Bool} | Errno
    descriptor = LibC.open(path.check_no_null_byte, flags, permissions)
    descriptor == -1 ? Errno.value : {descriptor, true}
  end
end

# :nodoc:
module Crystal::System::File
  # The current directory.
  private CURRENT = -2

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

  def self.utime(atime : ::Time, mtime : ::Time, filename : String) : Nil
    times = StaticArray[Crystal::System::Time.to_timespec(atime), Crystal::System::Time.to_timespec(mtime)]
    return if LibC.utimensat(CURRENT, filename.check_no_null_byte, times, 0) == 0
    raise ::File::Error.from_errno("Error setting time on file", file: filename)
  end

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
  private def unbuffered_read(slice : Bytes) : Int32
    @fd_lock.awsm_check
    system_read(slice)
  end

  private def unbuffered_write(slice : Bytes) : Nil
    @fd_lock.awsm_check
    until slice.empty?
      slice += system_write(slice)
    end
  rescue error : IO::Error
    raise error unless error.os_error == Errno::EPIPE && exit_on_broken_pipe?
    LibC.exit 141
  end

  private def unbuffered_close : Nil
    return if @closed
    @closed = true
    event_loop.close(self) if @fd_lock.awsm_close?
  end
end
