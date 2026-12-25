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
      (global $quiet (export "__awsm_quiet") (mut i32) (i32.const 0))
      (global $sp (export "__stack_pointer") (mut i32) (i32.const 65536))
      (global (export "interruptions") (mut i32) (i32.const 0))
      (global (export "quiet") (mut i32) (i32.const 0))
      (tag $e (param i32))
      (table funcref (elem $double $throw))
      (func $switch (export "__awsm_switch"))
      (func $collect (export "__awsm_collect"))
      (func $boundary (export "__awsm_boundary"))
      (func $unswitchable (export "__awsm_unswitchable"))
      (func $bounded (export "__awsm_bounded"))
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
            (br $again)))
        (global.set 6 (global.get $quiet))
        (local.get $result)))
    WAT
end

private record Run, result : Int32?, log : Array(Int32), interruptions : Int32, quiet : Bool, frames : Int32

private def run(mod : Awsm::AST::Module, argument : Int32) : Run
  log = [] of Int32
  linker = Awsm::Runtime::Linker.new
  linker.define("env", "log", ->(value : Int32) { log << value unless value == -1; nil })
  instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, linker)
  result = begin
    instance.call("run", [Awsm::Value.i32(argument)])[0].as_i32
  rescue Awsm::Error::Base
  end
  values = {"interruptions", "quiet"}.map { |name| instance.export?(name).as(Awsm::Runtime::Global).value.as_i32 }
  Run.new(result, log, values[0], values[1] == 1, 0)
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

  it "puts off collecting garbage before exceptions" do
    functions = <<-WAT
      (func $allocate (call $collect))
      (func $test (param $n i32) (result i32)
        (block $fine
          (br_if $fine (i32.eqz (local.get $n)))
          (call $allocate)
          (throw $e (i32.const 1)))
        (i32.const 5))
      WAT
    mod = program(functions)
    Awsm::Bindgen::Interruption.apply(mod)
    run(mod, 0).result.should eq 5
    run(mod, 0).quiet.should be_false
    interruptions(functions, 0, 1).should eq [0, 0]
  end

  it "keeps putting off collecting garbage when an exception is caught meanwhile" do
    # `$rescue` does what the code of a landing pad does before it allocates again.
    functions = <<-WAT
      (func $rescue (result i32)
        (block $caught
          (try_table (catch_all $caught)
            (throw $e (i32.const 3))))
        (i32.const 0)
        (global.set $quiet)
        (call $log (i32.add (i32.const 100) (global.get $quiet)))
        ;; This is what allocating does.
        (block $quiet
          (br_if $quiet (global.get $quiet))
          (call $collect))
        (i32.const 4))
      (func $raise
        (throw $e (call $rescue)))
      (func $test (param $n i32) (result i32)
        (block $outer (result i32)
          (try_table (result i32) (catch $e $outer)
            (block $fine
              (br_if $fine (i32.eqz (local.get $n)))
              (call $raise))
            (call $rescue)))
        (i32.const 0)
        (global.set $quiet))
      WAT
    mod = program(functions)
    Awsm::Bindgen::Interruption.apply(mod)
    deferred = run(mod, 1)
    deferred.log.should eq [101]
    deferred.result.should eq 4
    deferred.interruptions.should eq 0
    # Whoever catches the exception that this was about lets it be collected again.
    deferred.quiet.should be_false
    run(mod, 0).log.should eq [100]
    run(mod, 0).interruptions.should eq 1
  end

  it "believes functions that say that they allocate only a little" do
    functions = ->(marker : String) { <<-WAT }
      (func $allocate
        #{marker}
        (loop $again
          (call $collect)
          (br_if $again (i32.const 0))))
      (func $test (param $n i32) (result i32)
        (call $allocate)
        (throw $e (i32.const 1)))
      WAT
    interruptions(functions.call(""), 1).should eq [1]
    interruptions(functions.call("(call $bounded)"), 1).should eq [0]
  end

  it "does not let other fibers run where they must not" do
    interruptions(<<-WAT, 1).should eq [1]
      (func $test (param $n i32) (result i32)
        (call $unswitchable)
        (call $collect)
        (i32.const 5))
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

  it "does not touch programs without the runtime" do
    mod = Awsm::Text::Parser.parse(%[(module (func (export "f") (if (i32.const 0) (then))))])
    Awsm::Bindgen::Interruption.apply(mod)
    mod.functions[0].body.size.should eq 2
  end
end
