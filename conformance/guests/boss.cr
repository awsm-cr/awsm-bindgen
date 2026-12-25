# Calls the functions of `worker`, several at once, and checks what they return.
require "./generated/boss"

alias Work = Boss::Test::Driver::Work

class Checks
  include Boss::Guest

  @count = 0_u32
  @failures = [] of String

  def check : {UInt32, Array(String)}
    at_once
    messages
    synchronous
    memory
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
    order = together([200_u32, 40_u32, 120_u32].map { |time| -> { Work.sleep(time) } })
    expect("calls end in the order of their times", order, [40, 120, 200])
    # One after the other, they take 360 ms.
    expect("calls wait at the same time", (Time.instant - start).total_milliseconds < 340, true)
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

  private def memory : Nil
    tokens = Array.new(100) { |i| Work.new_token("token #{i}") }
    sizes = together([-> { Work.churn(30).to_u32 }, -> { Work.sleep(1) }])
    expect("memory is used again", sizes.max < 16 << 20, true)
    expect("resources stay", tokens.map(&.name), Array.new(100) { |i| "token #{i}!" })
    tokens.each(&.drop)
    expect("resources end", Work.tokens, {0, 100})
  end
end

Boss.implement(Checks.new)
