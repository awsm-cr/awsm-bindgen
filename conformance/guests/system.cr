# Checks what WASI does not have, but programs may use: pipes, signals and processes.
# Also checks procs that return something else than their callers expect, which only
# matters in WebAssembly. `guests.cr` runs this.
require "awsm-bindgen/runtime"

module Checks
  class_property failures = 0

  def self.expect(name : String, actual, expected) : Nil
    return if actual == expected
    self.failures += 1
    puts "#{name}: #{actual.inspect} instead of #{expected.inspect}"
  end

  # Expects an error. Returns it.
  def self.expect_error(name : String, type : T.class, message : String, &) : T? forall T
    yield
    self.failures += 1
    puts "#{name}: no error"
  rescue error : T
    # Some name the object by its address.
    expect(name, error.message.try(&.gsub(/ \(#<.*?>\)/, "")), message)
    error
  end
end

# Fibers that write and read wait for each other, and notice when a pipe is closed.
def pipes : Nil
  reader, writer = IO.pipe
  data = Bytes.new(300_000) { |i| (i % 251).to_u8 }
  spawn do
    writer.write(data)
    writer.close
  end
  Checks.expect("more than fits into a pipe", reader.getb_to_end == data, true)
  Checks.expect("a pipe that ended", reader.read(Bytes.new(1)), 0)

  reader, writer = IO.pipe
  reader.close
  error = Checks.expect_error("a pipe that nobody reads", IO::Error, "write: Broken pipe") do
    writer << "x"
    writer.flush
  end
  Checks.expect("the reason", error.try(&.os_error), Errno::EPIPE)

  reader, writer = IO.pipe
  spawn { reader.close }
  Checks.expect_error("a pipe that is closed while someone reads", IO::Error, "Closed stream") { reader.read(Bytes.new(1)) }

  reader, writer = IO.pipe
  reader.read_timeout = 2.milliseconds
  Checks.expect_error("a pipe without data", IO::TimeoutError, "Read timed out") { reader.read(Bytes.new(1)) }
  writer.write_timeout = 2.milliseconds
  Checks.expect_error("a full pipe", IO::TimeoutError, "Write timed out") { writer.write(data) }
end

NONE = "Error executing process, as WebAssembly has none: 'ls': Function not implemented"

def processes : Nil
  Checks.expect_error("run", File::Error, NONE) { Process.run("ls", ["-l"]) }
  Checks.expect_error("run with an array", File::Error, NONE) { Process.run(["ls", "-l"]) }
  Checks.expect_error("run with a block", File::Error, NONE) { Process.run("ls", output: :pipe, &.output.gets_to_end) }
  Checks.expect_error("run with IO", File::Error, NONE) { Process.run("ls", input: IO::Memory.new("x"), output: IO::Memory.new) }
  Checks.expect_error("new", File::Error, NONE) { Process.new("ls", shell: true) }
  Checks.expect_error("exec", File::Error, NONE) { Process.exec("ls") }
  Checks.expect_error("system", File::Error, NONE) { system("ls") }
  error = Checks.expect_error("backticks", File::Error, NONE) { `ls` }
  Checks.expect("the reason", error.try(&.os_error), Errno::ENOSYS)
  Checks.expect("run?", Process.run?("ls", "-l"), nil)
  Checks.expect("numbers", {Process.pid, Process.pgid, Process.ppid, Process.exists?(1), Process.exists?(2)}, {1, 1, 0, true, false})
  Checks.expect("statuses", {Process::Status[3].exit_code, Process::Status[Signal::TERM].exit_reason}, {3, Process::ExitReason::SessionEnded})
end

def signals : Nil
  received = Channel(Signal | Process::ExitReason).new
  Signal::USR1.trap { |signal| received.send(signal) }
  Process.signal(Signal::USR1, Process.pid)
  Checks.expect("a handler", received.receive, Signal::USR1)
  Process.on_terminate { |reason| received.send(reason) }
  Process.signal(Signal::HUP, Process.pid)
  Checks.expect("a handler for the end", received.receive, Process::ExitReason::TerminalDisconnected)
  Signal::USR1.ignore
  Process.ignore_interrupts!
  {Signal::USR1, Signal::INT, Signal::CHLD, Signal::WINCH}.each { |signal| Process.signal(signal, Process.pid) }
  Checks.expect_error("another process", RuntimeError, "kill: No such process") { Process.signal(Signal::TERM, 2) }
  Checks.expect_error("a signal without handlers", RuntimeError, "sigaction: Invalid argument") { Signal::KILL.trap { } }
end

# Crystal accepts all of these.
class Handlers
  property nothing : (Int32 ->)?
  property text : (Int32 -> String)?
  property number : (Int32 -> Float64)?
  class_property seen = [] of String
end

lib LibC
  fun toupper(char : Int32) : Int32
end

record Large, a : Int64, b : Int64, c : Int64

def fail(number : Int32) : NoReturn
  raise "failed #{number}"
end

@[NoInline]
def call(handlers : Handlers, name : String) : Nil
  handlers.nothing.try(&.call(ARGV.size))
  Handlers.seen << name
end

def procs : Nil
  handlers = Handlers.new
  sum = ARGV.size
  handlers.nothing = ->(i : Int32) { sum += i + 1 }
  call(handlers, "Int32")
  handlers.nothing = ->(i : Int32) { i.to_i64 }
  call(handlers, "Int64")
  handlers.nothing = ->(i : Int32) { i.to_f }
  call(handlers, "Float64")
  handlers.nothing = ->(i : Int32) { i.to_s }
  call(handlers, "String")
  handlers.nothing = ->(i : Int32) { i == 0 ? "none" : i }
  call(handlers, "a union")
  handlers.nothing = ->(i : Int32) { Large.new(i, i, i) }
  call(handlers, "a struct")
  handlers.nothing = ->LibC.toupper(Int32)
  call(handlers, "a C function")
  handlers.nothing = ->(i : Int32) { sleep 1.millisecond; i }
  call(handlers, "a proc that waits")
  Checks.expect("procs instead of others without results", {Handlers.seen.size, sum}, {8, 1})

  handlers.nothing = ->(i : Int32) { fail(i) }
  Checks.expect_error("a proc that only raises", Exception, "failed 0") { call(handlers, "") }
  handlers.text = ->(i : Int32) { fail(i) }
  Checks.expect_error("such a proc instead of one with a result", Exception, "failed 1") { handlers.text.try(&.call(1)) }
  handlers.number = ->(i : Int32) { fail(i) }
  Checks.expect_error("such a proc instead of one with a number", Exception, "failed 2") { handlers.number.try(&.call(2)) }
  handlers.text = ->(i : Int32) { i.to_s }
  Checks.expect("a proc of the right type", handlers.text.try(&.call(3)), "3")
end

at_exit { puts "failures: #{Checks.failures}" }
at_exit { |status| Checks.expect("the exit status", status, 0) }
pipes
processes
signals
procs
Checks.expect("bytes that are no text", "好\xff是".encode("EUC-JP", invalid: :skip), Bytes[185, 165, 192, 167])
exit
