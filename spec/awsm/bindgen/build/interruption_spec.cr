require "../../../spec_helper"
require "../../../../src/awsm/bindgen/build"
require "awsm-wat"

# A program that logs what it does. `run` calls the function `$test` until it is no
# longer interrupted.
private def program(functions : String) : Awsm::AST::Module
  Awsm::Text::Parser.parse(<<-WAT)
    (module
      (import "env" "log" (func $log (param i32)))
      (type $unary (func (param i32) (result i32)))
      (memory (export "memory") 1)
      (global $state (export "__awsm_state") (mut i32) (i32.const 0))
      (global $frames (export "__awsm_frames") (mut i32) (i32.const 1024))
      (global $limit (export "__awsm_limit") (mut i32) (i32.const 1024))
      (global $due (export "__awsm_due") (export "due") (mut i32) (i32.const 0))
      (global $sp (export "__stack_pointer") (mut i32) (i32.const 65536))
      (global (export "interruptions") (mut i32) (i32.const 0))
      (global $held (export "__awsm_held") (mut i32) (i32.const 0))
      (tag $e (param i32))
      (table funcref (elem $double $throw $initializer))
      (func $switch (export "__awsm_switch"))
      (func $collect (export "__awsm_collect"))
      (func $boundary (export "__awsm_boundary"))
      (func $allocates (export "__awsm_allocates"))
      (func $safepoint (export "__awsm_safepoint")
        (global.set $due (i32.const 0))
        (br_if 0 (global.get $held))
        (call $collect))
      (func $once (export "__awsm_once") (param i32) (result i32)
        (call $log (i32.const 100))
        (call_indirect (type $unary) (local.get 0) (i32.const 2)))
      (func $uninterrupted (export "__awsm_once_uninterrupted") (param i32) (result i32)
        (call $boundary)
        (call $log (i32.const 100))
        (local.get 0))
      (func $initializer (param i32) (result i32)
        (call $collect)
        (local.get 0))
      (func $allocate
        (call $allocates)
        (global.set $due (i32.const 1)))
      (func $overflow (export "__awsm_overflow") (unreachable))
      (func $double (param i32) (result i32)
        (call $switch)
        (i32.mul (local.get 0) (i32.const 2)))
      (func $throw (param i32) (result i32)
        (call $switch)
        (throw $e (local.get 0)))
      #{functions}
      (func (export "run") (param i32) (result i32)
        (local $result i32)
        (local $sp i32)
        (call $boundary)
        (local.set $sp (global.get $sp))
        (block $done
          (loop $again
            (local.set $result (call $test (local.get 0)))
            (br_if $done (i32.eqz (global.get $state)))
            (call $log (i32.const -1))
            (global.set 5 (i32.add (global.get 5) (i32.const 1)))
            (global.set $state (i32.const 1))
            (global.set $due (i32.const 1))
            (br $again)))
        (local.get $result)))
    WAT
end

private record Run, result : Int32?, log : Array(Int32), interruptions : Int32

private def run(mod : Awsm::AST::Module, argument : Int32, due : Bool = false) : Run
  log = [] of Int32
  linker = Awsm::Runtime::Linker.new
  linker.define("env", "log", ->(value : Int32) { log << value unless value == -1; nil })
  instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, linker)
  instance.export?("due").as(Awsm::Runtime::Global).value = Awsm::Value.i32(1) if due
  result = begin
    instance.call("run", [Awsm::Value.i32(argument)])[0].as_i32
  rescue Awsm::Error::Base
  end
  Run.new(result, log, instance.export?("interruptions").as(Awsm::Runtime::Global).value.as_i32)
end

# Checks that a function does the same with and without being interrupted, and
# returns how often it is.
private def interruptions(functions : String, *arguments : Int32) : Array(Int32)
  arguments.to_a.map do |argument|
    expected = run(program(functions), argument)
    mod = program(functions)
    Awsm::Bindgen::Interruption.apply(mod)
    # Whatever is generated has to be a module that other engines accept, too.
    mod = Awsm::Binary::Parser.parse(Awsm::Binary::Encoder.encode(mod))
    actual = run(mod, argument)
    actual.log.should eq expected.log
    actual.result.should eq expected.result
    actual.interruptions
  end
end

describe Awsm::Bindgen::Interruption do
  it "continues with variables and operands" do
    interruptions(<<-WAT, 5).should eq [3]
      (func $test (param i32) (result i32)
        (local $long i64) (local $single f32) (local $double f64)
        (local.set $long (i64.const 0x123456789abcdef))
        (local.set $single (f32.const 1.5))
        (local.set $double (f64.const -2.25))
        (call $log (i32.const 1))
        (i32.add
          (i32.mul (local.get 0) (i32.const 100))
          (i32.add
            (call $double (i32.sub (local.get 0) (i32.const 1)))
            (call $double (call $double (local.get 0)))))
        (i32.add (i32.wrap_i64 (local.get $long)))
        (i32.add (i32.trunc_f32_s (local.get $single)))
        (i32.add (i32.trunc_f64_s (local.get $double)))
        (call $log (local.get 0)))
      WAT
  end

  it "continues in loops and blocks" do
    interruptions(<<-WAT, 0, 1, 2, 3, 7).should eq [2, 6, 10, 12, 26]
      (func $test (param $n i32) (result i32)
        (local $i i32) (local $j i32) (local $sum i32)
        (loop $outer
          (call $log (local.get $i))
          (local.set $j (i32.const 0))
          (block $skip
            (br_if $skip (i32.eqz (local.get $n)))
            (loop $inner
              (local.set $sum (i32.add (local.get $sum) (call $double (local.get $j))))
              (block $two
                (block $one
                  (block $zero
                    (br_table $zero $one $two (i32.rem_u (local.get $j) (i32.const 3))))
                  (call $log (call $double (i32.const 10)))
                  (br $two))
                (call $switch)
                (call $log (i32.const 11)))
              (local.set $j (i32.add (local.get $j) (i32.const 1)))
              (br_if $inner (i32.lt_u (local.get $j) (local.get $n)))))
          (call $switch)
          (local.set $i (i32.add (local.get $i) (i32.const 1)))
          (br_if $outer (i32.lt_u (local.get $i) (i32.const 2))))
        (local.get $sum))
      WAT
  end

  it "continues at the start of loops and blocks" do
    interruptions(<<-WAT, 3).should eq [10]
      (func $test (param $n i32) (result i32)
        (loop $a
          (block
            (loop $b
              (call $switch)
              (call $switch)
              (local.set $n (i32.sub (local.get $n) (i32.const 1)))
              (br_if $b (local.get $n))))
          (block
            (call $switch)
            (call $log (i32.const 1)))
          (call $log (call $double (block (result i32) (i32.add (call $double (i32.const 3)) (call $double (i32.const 4))))))
        )
        (local.get $n))
      WAT
  end

  it "continues where exceptions are caught" do
    interruptions(<<-WAT, 0, 1, 2).should eq [2, 2, 2]
      (func $test (param $n i32) (result i32)
        (local $m i32)
        (local.set $m (i32.const 7))
        (i32.add
          (i32.const 1000)
          (block $caught (result i32)
            (try_table (result i32) (catch $e $caught)
              (call $log (i32.const 1))
              (i32.add
                (call $double (local.get $n))
                (call_indirect (type $unary) (local.get $m) (i32.eq (local.get $n) (i32.const 1)))))
            (call $log (i32.const 2))
            (i32.add (local.get $m)))))
      WAT
  end

  it "continues in functions that call themselves" do
    interruptions(<<-WAT, 0, 5).should eq [1, 63]
      (func $test (param $n i32) (result i32)
        (call $switch)
        (call $log (local.get $n))
        (block $end
          (br_if $end (i32.eqz (local.get $n)))
          (return (i32.add
            (call $test (i32.sub (local.get $n) (i32.const 1)))
            (call $test (i32.sub (local.get $n) (i32.const 1))))))
        (i32.const 1))
      WAT
  end

  it "supports functions with many calls" do
    calls = String.build { |io| 1200.times { |i| io << "(call $switch) (local.set $n (i32.add (local.get $n) (i32.const #{i})))\n" } }
    interruptions("(func $test (param $n i32) (result i32) #{calls} (local.get $n))", 1).should eq [1200]
    calls = String.build { |io| 1200.times { |i| io << "(local.set $n (i32.xor (local.get $n) (call $double (i32.const #{i}))))\n" } }
    interruptions("(func $test (param $n i32) (result i32) #{calls} (local.get $n))", 1).should eq [1200]
  end

  it "does not interrupt functions that allocate a limited amount" do
    interruptions(<<-WAT, 1).should eq [0]
      (func $some (param i32) (result i32)
        (call $allocate)
        (call $allocate)
        (i32.add (local.get 0) (i32.const 1)))
      (func $test (param $n i32) (result i32)
        (call $some (call $some (local.get $n))))
      WAT
  end

  it "interrupts functions that the runtime calls at their start" do
    mod = program("(func $test (param $n i32) (result i32) (call $allocate) (i32.add (local.get $n) (i32.const 1)))")
    Awsm::Bindgen::Interruption.apply(mod)
    run(mod, 3, due: true).should eq Run.new(4, [] of Int32, 1)
    run(mod, 3).should eq Run.new(4, [] of Int32, 0)
  end

  it "interrupts loops that allocate" do
    interruptions(<<-WAT, 1, 5).should eq [0, 4]
      (func $test (param $n i32) (result i32)
        (local $sum i32)
        (loop $again
          (call $log (local.get $n))
          (call $allocate)
          (local.set $sum (i32.add (local.get $sum) (local.get $n)))
          (br_if $again (local.tee $n (i32.sub (local.get $n) (i32.const 1)))))
        (local.get $sum))
      WAT
  end

  # The loops do not matter here, but have to do the same in functions of their own.
  it "moves loops that are not interrupted" do
    interruptions(<<-WAT, 0, 1, 2, 3, 4, 7).should eq [2, 2, 2, 2, 2, 2]
      (func $test (param $n i32) (result i32)
        (local $i i32) (local $sum i64) (local $f f64) (local $unused i32)
        (local.set $sum (i64.const 1000))
        (call $switch)
        (block $done
          (block $three
            (loop $one
              (local.set $unused (local.get $i))
              (br_if $done (i32.eq (local.get $n) (i32.const 1)))
              (br_if $three (i32.eq (local.get $n) (i32.const 3)))
              (local.set $sum (i64.add (local.get $sum) (i64.extend_i32_u (local.get $i))))
              (local.set $f (f64.add (local.get $f) (f64.const 1.5)))
              (block
                (block
                  (br_table 0 1 3 1 (i32.sub (local.get $n) (i32.const 5))))
                (call $log (local.get $i)))
              (br_if $one (i32.lt_u (local.tee $i (i32.add (local.get $i) (i32.const 1))) (i32.const 5))))
            (call $log (i32.const 50)))
          (call $log (i32.const 51))
          (loop $two
            (loop $inner
              (local.set $i (i32.sub (local.get $i) (i32.const 1)))
              (br_if $inner (i32.gt_s (local.get $i) (i32.const 2))))
            (br_if $done (i32.eqz (local.get $n)))
            (local.set $n (i32.sub (local.get $n) (i32.const 1)))
            (br $two)))
        (loop $long
          (call $switch)
          (br_if $long (i32.const 0)))
        (call $log (local.get $i))
        (call $log (local.get $n))
        (i32.add (i32.wrap_i64 (local.get $sum)) (i32.trunc_f64_s (local.get $f))))
      WAT
  end

  it "keeps variables of loops that raise exceptions" do
    interruptions(<<-WAT, 0, 3).should eq [1, 1]
      (func $test (param $n i32) (result i32)
        (local $i i32)
        (loop $long
          (call $switch)
          (br_if $long (i32.const 0)))
        (block $caught (result i32)
          (try_table (catch $e $caught)
            (loop $again
              (local.set $i (i32.add (local.get $i) (i32.const 1)))
              (block $fine
                (br_if $fine (i32.ne (local.get $i) (local.get $n)))
                (throw $e (i32.const 100)))
              (br_if $again (i32.lt_u (local.get $i) (i32.const 5)))))
          (i32.const 200))
        (i32.add (local.get $i)))
      WAT
  end

  it "interrupts the outer one of two loops if only that allocates again" do
    interruptions(<<-WAT, 3).should eq [2]
      (func $test (param $n i32) (result i32)
        (local $i i32)
        (loop $outer
          (local.set $i (i32.const 3))
          (block $found
            (loop $inner
              (br_if $found (i32.eqz (local.tee $i (i32.sub (local.get $i) (i32.const 1)))))
              (call $log (local.get $i))
              (br $inner)))
          (call $allocate)
          (br_if $outer (local.tee $n (i32.sub (local.get $n) (i32.const 1)))))
        (local.get $i))
      WAT
  end

  it "interrupts functions that allocate and call themselves" do
    interruptions(<<-WAT, 0, 3).should eq [0, 14]
      (func $test (param $n i32) (result i32)
        (call $allocate)
        (block $end
          (br_if $end (i32.eqz (local.get $n)))
          (return (i32.add
            (call $test (i32.sub (local.get $n) (i32.const 1)))
            (call $test (i32.sub (local.get $n) (i32.const 1))))))
        (i32.const 1))
      WAT
  end

  it "does not count what is allocated before an exception" do
    interruptions(<<-WAT, 0, 1, 3).should eq [0, 0, 0]
      (func $test (param $n i32) (result i32)
        (loop $again
          (block $fine
            (br_if $fine (i32.ne (local.get $n) (i32.const 1)))
            (call $allocate)
            (throw $e (i32.const 1)))
          (br_if $again (i32.gt_s (local.tee $n (i32.sub (local.get $n) (i32.const 1))) (i32.const 1))))
        (i32.const 5))
      WAT
  end

  it "does not interrupt what leads to an exception" do
    # Only the last loop is interrupted, from its second round on.
    interruptions(<<-WAT, 0, 1, 5).should eq [0, 1, 5]
      (func $message (param i32) (result i32)
        (local $i i32)
        (loop $again
          (call $allocate)
          (local.set $i (i32.add (local.get $i) (i32.const 1)))
          (br_if $again (i32.lt_u (local.get $i) (i32.const 10))))
        (call $log (local.get 0))
        (i32.add (local.get 0) (local.get $i)))
      (func $check (param i32) (result i32)
        (block $fine
          (br_if $fine (i32.eqz (i32.and (local.get 0) (i32.const 1))))
          (throw $e (call $message (local.get 0))))
        (local.get 0))
      (func $rescue (param i32) (result i32)
        (block $caught (result i32)
          (try_table (result i32) (catch $e $caught) (call $check (local.get 0)))))
      (func $test (param i32) (result i32)
        (local $i i32) (local $sum i32)
        (loop $again
          (call $allocate)
          (local.set $sum (i32.add (local.get $sum) (call $rescue (local.get $i))))
          (local.set $i (i32.add (local.get $i) (i32.const 1)))
          (br_if $again (i32.le_u (local.get $i) (local.get 0))))
        (local.get $sum))
      WAT
  end

  it "interrupts loops in which exceptions are caught" do
    interruptions(<<-WAT, 1, 4).should eq [0, 3]
      (func $fail (param $n i32) (result i32)
        (call $allocate)
        (throw $e (local.get $n)))
      (func $attempt (param $n i32) (result i32)
        (block $caught (result i32)
          (try_table (result i32) (catch $e $caught)
            (call $fail (local.get $n)))))
      (func $test (param $n i32) (result i32)
        (local $sum i32)
        (loop $again
          (local.set $sum (i32.add (local.get $sum) (call $attempt (local.get $n))))
          (br_if $again (local.tee $n (i32.sub (local.get $n) (i32.const 1)))))
        (local.get $sum))
      WAT
  end

  it "interrupts initializers only if that is possible" do
    uses = "(func $use (param i32) (result i32) (call $once (local.get 0)))"
    interruptions(<<-WAT, 4).should eq [0]
      #{uses}
      (func $test (param $n i32) (result i32) (call $use (local.get $n)))
      WAT
    interruptions(<<-WAT, 4).should eq [2]
      (func $test (param $n i32) (result i32) (i32.add (call $once (local.get $n)) (call $double (local.get $n))))
      WAT
  end

  it "keeps the variables of functions with very many calls" do
    count = 300
    interruptions(<<-WAT, 4).should eq [count]
      (func $test (param $n i32) (result i32)
        (local #{"i32 " * count})
        #{(1..count).join('\n') { |i| "(local.set #{i} (call $double (i32.add (local.get $n) (i32.const #{i}))))" }}
        (local.get $n)
        #{(1..count).join('\n') { |i| "(i32.mul (i32.const 31)) (i32.add (local.get #{i}))" }})
      WAT
  end

  it "checks the size of the stack" do
    functions = <<-WAT
      (func $test (param $size i32) (result i32)
        (local $sp i32)
        (global.set $sp (local.tee $sp (i32.sub (global.get $sp) (local.get $size))))
        (global.set $sp (i32.add (local.get $sp) (local.get $size)))
        (i32.const 5))
      WAT
    mod = program(functions)
    Awsm::Bindgen::Interruption.apply(mod)
    run(mod, 60_000).result.should eq 5
    run(mod, 65_000).result.should be_nil
  end

  # The optimizer may keep nothing but `pointer - 8` if it needs `pointer[i - 1]`.
  it "saves what an address before an object was calculated from" do
    saved = ->(offset : Int32, use : String) do
      mod = program(<<-WAT)
        (func $test (param $pointer i32) (result i32)
          (local $before i32) (local $copy i32) (local $i i32)
          (local.set $before (i32.add (local.get $pointer) (i32.const #{offset})))
          (local.set $i (i32.const 8))
          (local.set $copy (local.get $before))
          (loop $again
            (call $switch)
            (br_if $again (i32.lt_u (local.tee $i (i32.add (local.get $i) (i32.const 8))) (i32.const 32))))
          #{use})
        WAT
      Awsm::Bindgen::Interruption.apply(mod)
      instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, Awsm::Runtime::Linker.new.tap(&.define("env", "log", ->(value : Int32) { nil })))
      instance.call("run", [Awsm::Value.i32(0x4320)])
      memory = instance.export?("memory").as(Awsm::Runtime::Memory)
      (0...16).map { |i| memory.read(Int32, 1024 + i * 4) }
    end
    load = "(i32.load (i32.add (local.get $copy) (local.get $i)))"
    saved.call(-8, load).should contain 0x4320
    saved.call(-8, load).should contain 0x4318
    # Those cannot be addresses, or are not before the object.
    saved.call(-8, "(i32.mul (local.get $copy) (local.get $i))").should_not contain 0x4320
    saved.call(8, load).should_not contain 0x4320
  end

  it "saves what operands were calculated from" do
    mod = program(<<-WAT)
      (func $test (param $pointer i32) (result i32)
        (i32.load (i32.add (i32.add (local.get $pointer) (i32.const -4)) (call $double (i32.const 4)))))
      WAT
    Awsm::Bindgen::Interruption.apply(mod)
    instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, Awsm::Runtime::Linker.new.tap(&.define("env", "log", ->(value : Int32) { nil })))
    instance.call("run", [Awsm::Value.i32(0x4320)])
    memory = instance.export?("memory").as(Awsm::Runtime::Memory)
    (0...16).map { |i| memory.read(Int32, 1024 + i * 4) }.should contain 0x4320
  end

  it "tells variables with the address after an object from others" do
    saved = ->(change : String) do
      mod = program(<<-WAT)
        (func $test (param $pointer i32) (result i32)
          (local $i i32) (local $address i32)
          (local.set $i (call $double (i32.const 0)))
          (local.set $address #{change})
          (drop (call $double (i32.const 1)))
          (i32.load (local.get $address)))
        WAT
      Awsm::Bindgen::Interruption.apply(mod)
      instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, Awsm::Runtime::Linker.new.tap(&.define("env", "log", ->(value : Int32) { nil })))
      instance.call("run", [Awsm::Value.i32(0x4320)])
      memory = instance.export?("memory").as(Awsm::Runtime::Memory)
      (0...16).map { |i| memory.read(Int32, 1024 + i * 4) }
    end
    saved.call("(i32.add (local.get $pointer) (local.get $i))").should contain 0x431f
    saved.call("(local.tee $address (local.get $pointer)) (drop (i32.load (i32.sub (local.get $address) (local.get $i))))").should contain 0x431f
    saved.call("(local.get $pointer)").should_not contain 0x431f
  end

  it "says where constant data ends" do
    constants = ->(names : String, data : String) do
      mod = program(%[(global (export "constants") (export "__awsm_constants") (mut i32) (i32.const 0)) (func $test (param i32) (result i32) (local.get 0)) #{data}])
      mod.custom_sections << Awsm::AST::CustomSection.new("name", names.to_slice)
      Awsm::Bindgen::Interruption.apply(mod)
      instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, Awsm::Runtime::Linker.new.tap(&.define("env", "log", ->(value : Int32) { nil })))
      instance.export?("constants").as(Awsm::Runtime::Global).value.as_i32
    end
    names = "\u{9}\u{11}\u{2}\u{0}\u{7}.rodata\u{1}\u{5}.data"
    first = %[(data (i32.const 2048) "abcde")]
    second = %[(data (i32.const 2056) "f")]
    constants.call(names, first + second).should eq 2053
    # Nothing is known without names, or if there is something else before it.
    constants.call("", first + second).should eq 0
    constants.call(names[0, 5], first + second).should eq 0
    constants.call(names, second + first).should eq 0
  end

  it "does not accept programs that are not valid" do
    ["(module (func (export \"f\") (result i32) (i64.const 1)))", "(module (func (export \"f\") (drop)))"].each do |text|
      expect_raises(Awsm::Bindgen::BuildError, "the program is not valid") { Awsm::Bindgen::Interruption.apply(Awsm::Text::Parser.parse(text)) }
    end
    mod = program("(func $test (param i32) (result i32) (call $switch) (local.get 0)) (func (export \"f\") (result i32) (i64.const 1))")
    expect_raises(Awsm::Bindgen::BuildError, "the program is not valid") { Awsm::Bindgen::Interruption.apply(mod) }
  end

  it "does not touch programs without the runtime" do
    mod = Awsm::Text::Parser.parse(%[(module (func (export "f") (if (i32.const 0) (then))))])
    Awsm::Bindgen::Interruption.apply(mod)
    mod.functions[0].body.size.should eq 2
  end
end
