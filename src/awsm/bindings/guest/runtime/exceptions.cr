# Crystal's standard library ends the program when something is raised in
# WebAssembly. Nothing but that is missing: the compiler generates code that
# handles exceptions, and `awsm-bindgen build` makes WebAssembly of it.

# :nodoc:
# Raises *exception* with an empty callstack in WebAssembly guests.
def raise(exception : Exception) : NoReturn
  # There is no way to find out what called what.
  exception.callstack ||= Exception::CallStack.empty
  raise_without_backtrace(exception)
end

# :nodoc:
# Invokes the compiler's `__crystal_raise` intrinsic for *exception* without capturing a backtrace.
def raise_without_backtrace(exception : Exception) : NoReturn
  # The compiler calls the same function to continue after `ensure`.
  __crystal_raise(exception.as(Void*))
end
