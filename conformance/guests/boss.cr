# Calls the functions of `worker`, several at once, and checks what they return.
require "./generated/boss"

alias Work = Boss::Test::Driver::Work
alias Late = Boss::Test::Driver::Late
alias Impatient = Boss::Test::Driver::Impatient

class Checks
  include Boss::Guest

  @count = 0_u32
  @failures = [] of String

  def check : {UInt32, Array(String)}
    at_once
    messages
    synchronous
    jobs
    memory
    arguments
    cancelled
    {@count, @failures}
  end

  private def expect(name : String, actual, expected) : Nil
    @count += 1
    @failures << "#{name}: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
  end

  # Runs the blocks at once and returns their results in the order in which they end.
  private def together(blocks : Array(-> UInt32)) : Array(UInt32)
    results = Channel(UInt32).new
    blocks.each { |block| spawn { results.send(block.call) } }
    blocks.map { results.receive }
  end

  private def at_once : Nil
    start = Time.instant
    order = together([1000_u32, 200_u32, 600_u32].map { |time| -> { Work.sleep(time) } })
    expect("calls end in the order of their times", order, [200, 600, 1000])
    # One after the other, they take 1800 ms.
    expect("calls wait at the same time", (Time.instant - start).total_milliseconds < 1700, true)
    expect("many calls", together((0_u32...100_u32).map { |i| -> { Work.sleep(i % 10) } }).sum, 450)
    expect("fibers with calls", Work.sum(200), (0...200).sum { |i| i % 7 + i })
    spinning = [-> { Work.spin }, -> { Work.sleep(20).tap { Work.stop } }]
    expect("a call that does not wait", together(spinning).size, 2)
    select
    when timeout(5.milliseconds)
      expect("timeout", true, true)
    when Channel(Nil).new.receive
      expect("timeout", false, true)
    end
  end

  private def messages : Nil
    received = Channel(UInt32).new
    3.times { spawn { received.send(Work.receive) } }
    3_u32.times { |i| spawn { Work.send(i) } }
    expect("a call that waits for another", Array.new(3) { received.receive }.sort, [0, 1, 2])
    Work.leave(7)
    expect("a fiber that goes on after its call", Work.receive, 7)
  end

  private def synchronous : Nil
    expect("fibers in a synchronous function", Work.count(20), 20)
    expect("waiting in a synchronous function", Work.block, ["Awsm::Bindings::WouldBlockError"] * 2)
    # Nothing is wrong afterwards.
    expect("fibers in a synchronous function, again", Work.count(20), 20)
    expect("exceptions", Work.rescue_all, ["KeyError: deep", "ensure", "IndexError", "ArgumentError", "OverflowError", "TypeCastError", "ArgumentError", "in a fiber"])
  end

  # The resources belong to the other component.
  private def jobs : Nil
    results = [] of UInt32
    Work.jobs(5).each do |job|
      input = job.input
      next job.drop if input == 5
      job.complete(input * input)
      results << Work.finish(job)
    end
    expect("resources of another component", results, [1, 4, 9, 16])
    expect("resources that are not given back", Work.dropped_jobs, 1)
  end

  private def memory : Nil
    tokens = Array.new(100) { |i| Work.new_token("token #{i}") }
    sizes = together([-> { Work.churn(30).to_u32 }, -> { Work.sleep(1) }])
    expect("memory is used again", sizes.max < 16 << 20, true)
    expect("resources stay", tokens.map(&.name), Array.new(100) { |i| "token #{i}!" })
    dangling, finalized = Work.weak(200)
    expect("weak references in finalizers", dangling, 0)
    # Some may look as if they were in use.
    expect("finalizers", finalized > 100, true)
    tokens.each(&.drop)
    expect("resources end", Work.tokens, {0, 100})
  end

  # What is passed on has to stay until it is read, which may be much later.
  private def arguments : Nil
    results = Channel(UInt32).new(40)
    20.times do |i|
      spawn { results.send(pass_text(i)) }
      spawn { results.send(pass_bytes(i)) }
    end
    Fiber.yield
    3.times do
      GC.collect
      Array.new(5000) { |i| "something else #{i}".ljust(60) }
    end
    Late.open
    expected = Array.new(40) { |i| text(i // 2).bytes.sum(0_u32) }
    expect("arguments that are read later", Array.new(40) { results.receive }.sort, expected.sort)
  end

  # Nothing else refers to the arguments of these calls.
  @[NoInline]
  private def pass_text(number : Int32) : UInt32
    Late.text(text(number))
  end

  @[NoInline]
  private def pass_bytes(number : Int32) : UInt32
    Late.bytes(text(number).to_slice.dup)
  end

  @[NoInline]
  private def text(number : Int32) : String
    "argument #{number}".ljust(60, '.')
  end

  private def cancelled : Nil
    # It returns nevertheless.
    expect("a cancelled call", Impatient.pause(20), 2)
    expect("calls after a cancelled one", Work.sleep(1), 1)
  end
end

Boss.implement(Checks.new)
