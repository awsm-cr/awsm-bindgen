# What the specs of Crystal's standard library need to run in WebAssembly, where
# there are no processes to compile and run other programs with. This replaces what
# their `spec_helper` has for that.

private def no_processes
  pending! "WebAssembly has no processes"
end

def compile_file(source_file, *, bin_name = "executable_file", flags = %w(), file = __FILE__, &)
  no_processes
  yield ""
end

def assert_compile_error(source, expected_error, *, flags = %w(), file = __FILE__, line = __LINE__)
  no_processes
end

def compile_source(source, flags = %w(), file = __FILE__, &)
  no_processes
  yield ""
end

def compile_and_run_file(source_file, flags = %w(), runtime_args = %w(), file = __FILE__)
  no_processes
  {Process::Status.new(0), "", ""}
end

def compile_and_run_source(source, flags = %w(), runtime_args = %w(), file = __FILE__)
  no_processes
  {Process::Status.new(0), "", ""}
end

def compile_and_run_source_with_c(c_code, crystal_code, flags = %w(--debug), file = __FILE__, &)
  no_processes
  yield({Process::Status.new(0), "", ""})
end
