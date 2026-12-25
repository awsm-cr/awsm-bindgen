# Uses what Crystal needs a runtime for: fibers, exceptions, and garbage collection.
require "weak_ref"
require "./generated/worker"

alias Pause = Worker::Test::Driver::Pause
alias Work = Worker::Exports::Test::Driver::Work

class Token
  include Work::Token

  # How many are alive, and how many there were.
  class_property alive = 0_u32
  class_property count = 0_u32

  getter name : String

  def initialize(@name)
    Token.alive += 1
    Token.count += 1
  end

  def drop : Nil
    Token.alive -= 1
  end
end

# Refers to an object without keeping it.
class Observer
  # How many were finalized, and how many of them saw something else.
  class_property count = 0_u32
  class_property dangling = 0_u32

  @token : WeakRef(Array(String))

  def initialize(name : String)
    @token = WeakRef.new([name])
  end

  def finalize
    # This takes the place of what is gone.
    others = Array.new(20) { |i| [i] }
    Observer.count += 1
    token = @token.value
    Observer.dangling += 1 if token && others.any? { |other| other.object_id == token.object_id }
  end
end

# Has to be done by others.
class Job
  include Work::Job

  class_property dropped = 0_u32
  getter input : UInt32
  getter output : UInt32?

  def initialize(@input)
  end

  def complete(output : UInt32) : Nil
    @output = output
  end

  def drop : Nil
    Job.dropped += 1
  end
end

class Crew
  include Work::Guest

  @mail = Channel(UInt32).new

  def sleep(milliseconds : UInt32) : UInt32
    ::sleep milliseconds.milliseconds
    milliseconds
  end

  def pause(milliseconds : UInt32) : UInt32
    Pause.milliseconds(milliseconds)
  end

  def send(value : UInt32) : Nil
    @mail.send(value)
  end

  def receive : UInt32
    @mail.receive
  end

  @spinning = false

  def spin : UInt32
    @spinning = true
    turns = 0_u32
    while @spinning
      Fiber.yield
      turns += 1
    end
    turns
  end

  def stop : Nil
    @spinning = false
  end

  def sum(count : UInt32) : UInt64
    results = Channel(UInt32).new
    count.times do |i|
      spawn { results.send(Pause.milliseconds(i % 7) + i) }
    end
    count.times.sum(0_u64) { results.receive }
  end

  def leave(value : UInt32) : Nil
    spawn do
      Pause.milliseconds(5)
      @mail.send(value)
    end
  end

  def count(fibers : UInt32) : UInt32
    results = Channel(UInt32).new(3)
    fibers.times do |i|
      spawn do
        Fiber.yield
        ::sleep (i % 3).milliseconds
        results.send(i)
      end
    end
    found = Set(UInt32).new
    fibers.times { found << results.receive }
    found.size.to_u32
  end

  def block : Array(String)
    [rescued { Pause.milliseconds(20) }, rescued { Pause.after(Awsm::Bindings::Future(Nil).new { }).read }]
  end

  private def rescued(&) : String
    yield
    "nothing"
  rescue error
    error.class.name
  end

  def rescue_all : Array(String)
    order = [] of String
    deep = 200.times.reduce(-> { raise KeyError.new("deep") }) { |inner, _| -> { inner.call; nil } }
    begin
      deep.call
    rescue error : IndexError | KeyError
      order << "#{error.class}: #{error.message}"
    else
      order << "else"
    ensure
      order << "ensure"
    end
    order << rescued { [1, 2][order.size + 5] }
    order << rescued { "x".to_i }
    order << rescued { Int32::MAX + order.size }
    order << rescued { order.size.as(Int32 | String).as(String) }
    order << rescued { rescued { raise "inner" }.not_nil!.to_i(36) }
    failure = Channel(Exception?).new
    spawn do
      raise "in a fiber"
    rescue error
      failure.send(error)
    end
    order << failure.receive.to_s
    order
  end

  def churn(megabytes : UInt32) : UInt64
    kept = {} of String => Array(String)
    (megabytes * 100).times do |i|
      # Together these are 10 KB.
      kept["#{i % 50}"] = Array.new(100) { |j| "#{i} #{j}".ljust(60) }
      Fiber.yield if i % 100 == 0
    end
    raise "wrong content" unless kept.all? { |key, lines| lines.size == 100 && lines.all? { |line| line.to_i(strict: false) % 50 == key.to_i } }
    raise "wrong objects finalized" unless finalized_in_time?(100)
    # Nothing but exceptions, of which each has at least 32 bytes.
    (megabytes * 30_000).times { |i| raise "not rescued" unless refused?(i) }
    GC.stats.heap_size
  end

  private class Counted
    class_property finalized = 0

    def initialize(@number : Int32)
    end

    getter number

    def finalize
      @@finalized += 1
    end
  end

  # Whether objects with finalizers stay for as long as they are used, and not longer.
  private def finalized_in_time?(count : Int32) : Bool
    Counted.finalized = 0
    objects = Array.new(count) { |i| Counted.new(i) }
    weak = objects.map { |object| WeakRef.new(object) }
    GC.collect
    return false unless Counted.finalized == 0 && weak.all?(&.value)
    return false unless objects.sum(&.number) == count * (count - 1) // 2
    objects.clear
    GC.collect
    Counted.finalized > count // 2
  end

  private def refused?(number : UInt32) : Bool
    raise IndexError.new if number >= 0
    false
  rescue IndexError
    true
  end

  def new_token(name : String) : Work::Token
    Token.new("#{name}!")
  end

  def jobs(count : UInt32) : Awsm::Bindings::Stream(Work::Job)
    number = 0_u32
    Awsm::Bindings::Stream(Work::Job).new do
      Fiber.yield
      [Job.new(number += 1).as(Work::Job)] if number < count
    end
  end

  def finish(job : Work::Job) : UInt32
    job.as(Job).output || 0_u32
  end

  def dropped_jobs : UInt32
    Job.dropped
  end

  def weak(count : UInt32) : {UInt32, UInt32}
    observe(count)
    100.times do
      GC.collect
      Fiber.yield
      break if Observer.count >= count
    end
    {Observer.dangling, Observer.count}
  end

  @[NoInline]
  private def observe(count : UInt32) : Nil
    count.times { |i| Observer.new("token #{i}") }
  end

  def tokens : {UInt32, UInt32}
    {Token.alive, Token.count}
  end
end

Work.implement(Crew.new)
