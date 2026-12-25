# Checks with random programs that making them interruptible (see
# `Awsm::Bindgen::Interruption`) does not change what they do.
#
#     crystal build conformance/interruption.cr -o interruption
#     ./interruption --seed 1 --count 1000
#
# Each program has several functions that call each other, with variables of all types
# and everything that LLVM generates: nested blocks and loops, tables of branches,
# operands that wait during calls, and exceptions. It runs as it is, and then with
# all of its interruptions. Both have to log the same and return the same, or both
# have to fail. Programs only depend on their number.
require "option_parser"
require "awsm-runtime"
require "awsm-wat"
require "../src/awsm/bindgen/build"

# Writes the text of a program.
class Writer
  TYPES = %w(i32 i64 f32 f64 v128)

  # What functions return. Those with vectors that can be interrupted are refused.
  RESULTS = TYPES[0, 4]

  # A function that others can call, and whether it is in the table.
  record Function, name : String, params : Array(String), result : String?

  # Labels that can be branched to, with the type of the value that this takes.
  record Label, name : String, type : String?

  @locals = [] of String
  @labels = [] of Label
  @result : String?
  @functions = [] of Function
  @count = 0
  @budget = 0

  # Whether functions must not call those in the table.
  @leaves = false

  # A variable that is needed if there is an exception.
  @kept : Int32?

  # Whether nothing can be interrupted here. Such loops become functions of their own.
  @plain = false

  def initialize(seed : Int32)
    @random = Random.new(seed)
    @output = IO::Memory.new
  end

  def write : String
    types = String.build do |io|
      RESULTS.each { |type| io << "(type $#{type} (func (param i32 #{type}) (result #{type})))\n" }
    end
    count = @random.rand(2..6)
    count.times { |i| function("$f#{i}", Array.new(@random.rand(0..4)) { TYPES.sample(@random) }, @random.rand(4) == 0 ? nil : RESULTS.sample(@random)) }
    # These are called by way of the table. In most programs they call nothing, as
    # those where functions call each other in circles tend to run out of fuel.
    functions = @functions.dup
    @functions.clear unless circles = @random.rand(6) == 0
    @leaves = !circles
    RESULTS.each_with_index { |type, i| function("$t#{i}", ["i32", type], type) }
    @functions = functions + @functions unless circles
    @leaves = false
    function("$test", ["i32"], "i32", final: true)
    <<-WAT
      (module
        (import "env" "log" (func $log (param i32)))
        #{types}
        ;; Functions may call each other by way of the table until there is no fuel.
        (memory (export "memory") 64)
        (global $state (export "state") (export "__awsm_state") (mut i32) (i32.const 0))
        (global $frames (export "frames") (export "__awsm_frames") (mut i32) (i32.const 1024))
        (global $limit (export "__awsm_limit") (mut i32) (i32.const 1024))
        (global $due (export "__awsm_due") (mut i32) (i32.const 0))
        (global $sp (export "__stack_pointer") (mut i32) (i32.const 0x400000))
        (global $interruptions (export "interruptions") (mut i32) (i32.const 0))
        (global $held (export "__awsm_held") (mut i32) (i32.const 0))
        ;; Nothing runs forever, and functions do not call each other too often.
        (global $fuel (mut i32) (i32.const 1500))
        (tag $e (param i32))
        (table funcref (elem $t0 $t1 $t2 $t3))
        (func $switch (export "__awsm_switch"))
        (func $collect (export "__awsm_collect"))
        (func $boundary (export "__awsm_boundary"))
        (func $allocates (export "__awsm_allocates"))
        ;; Garbage is collected at every safepoint after something was allocated.
        (func $safepoint (export "__awsm_safepoint")
          (global.set $due (i32.const 0))
          (call $garbage))
        ;; Garbage has to wait during calls that lead to an exception.
        (func $garbage
          (br_if 0 (global.get $held))
          (call $collect))
        (func $overflow (export "__awsm_overflow") (unreachable))
        (func $allocate
          (call $allocates)
          (global.set $due (i32.const 1)))
        (func $burn
          (block $left
            (br_if $left (i32.gt_s (global.get $fuel) (i32.const 0)))
            (unreachable))
          (global.set $fuel (i32.sub (global.get $fuel) (i32.const 1))))
        #{@output}
        (func (export "run") (param i32) (result i32)
          (local $result i32)
          (call $boundary)
          (block $caught (result i32)
            (try_table (catch $e $caught)
              (block $done
                (loop $again
                  (local.set $result (call $test (local.get 0)))
                  (br_if $done (i32.eqz (global.get $state)))
                  (global.set $interruptions (i32.add (global.get $interruptions) (i32.const 1)))
                  (global.set $state (i32.const 1))
                  (global.set $due (i32.const 1))
                  (br $again)))
              ;; Nothing may be left of what waited for an exception.
              (call $log (global.get $held))
              (return (local.get $result)))
            (unreachable))
          (call $log)
          (i32.const -1)))
      WAT
  end

  private def function(name : String, params : Array(String), result : String?, final : Bool = false) : Nil
    @locals = params + TYPES.sample(5, @random) + Array.new(@random.rand(0..4)) { TYPES.sample(@random) }
    @result = result
    @labels.clear
    @budget = final ? 60 : 40
    @output << "(func #{name} #{params.map { |type| "(param #{type})" }.join(' ')} #{result ? "(result #{result})" : ""}\n"
    @output << "(local #{@locals[params.size..].join(' ')})\n(call $burn)\n"
    @output << "(call $switch)\n" if final
    # Loops are only moved if there is one like this, or if they have others in them.
    @output << "(loop (call $switch) (br_if 0 (i32.const 0)))\n" if @random.rand(2) == 0
    sequence(3, @random.rand(2..5))
    # Every variable counts.
    @locals.each_with_index { |type, i| @output << log(type, "(local.get #{i})") << '\n' } if @random.rand(2) == 0
    result.try { |type| @output << expression(type, 3) }
    @output << ")\n"
    @functions << Function.new(name, params, result)
  end

  private def log(type : String, value : String) : String
    number = case type
             when "i32" then value
             when "i64" then "(i32.wrap_i64 (i64.xor #{value} (i64.const 0x1234567)))"
             when "f32" then "(i32.reinterpret_f32 #{value})"
             when "f64" then "(i32.wrap_i64 (i64.shr_u (i64.reinterpret_f64 #{value}) (i64.const 20)))"
             else            "(i32x4.extract_lane #{@random.rand(4)} #{value})"
             end
    "(call $log #{number})"
  end

  private def name(prefix : String) : String
    "$#{prefix}#{@count += 1}"
  end

  private def sequence(depth : Int32, count : Int32) : Nil
    count.times { statement(depth) }
  end

  private def statement(depth : Int32) : Nil
    @budget -= 1
    choice = depth == 0 || @budget < 0 ? @random.rand(8) : @random.rand(18)
    return plain_statement(depth, choice) if @plain
    case choice
    when 0, 1 then set
    when 2    then @output << "(call $switch)\n"
    when 3    then @output << (@random.rand(4) == 0 ? "(call $garbage)\n" : "(call $allocate)\n")
    when 4
      type = TYPES.sample(@random)
      @output << log(type, expression(type, 2)) << '\n'
    when 5    then branch
    when 6, 7 then call
    when 8, 9 then loop_(depth)
    when 10   then block(depth)
    when 11   then table(depth)
    when 12   then raising(depth)
    when 13   then deep(depth)
    when 14   then leaving
    else           catching(depth)
    end
  end

  private def plain_statement(depth : Int32, choice : Int32) : Nil
    case choice
    when 0..3
      set
    when 4
      type = TYPES.sample(@random)
      @output << log(type, expression(type, 2)) << '\n'
    when 5, 6   then branch
    when 7      then repeat
    when 8..10  then loop_(depth)
    when 11, 12 then table(depth)
    when 13, 14 then raising(depth)
    when 15     then deep(depth)
    else             block(depth)
    end
  end

  # Starts another round of any loop around.
  private def repeat : Nil
    labels = @labels.select(&.type)
    @output << again(labels.sample(@random).name) unless labels.empty?
  end

  private def again(label : String) : String
    "(global.set $fuel (i32.sub (global.get $fuel) (i32.const 1)))\n" \
    "(br_if #{label} (i32.and (i32.gt_s (global.get $fuel) (i32.const 1300)) #{condition}))\n"
  end

  private def set : Nil
    index = (@kept if @random.rand(4) == 0) || @random.rand(@locals.size)
    @output << "(local.set #{index} #{expression(@locals[index], 3)})\n"
  end

  private def branch : Nil
    labels = @labels.select { |label| label.type.nil? }
    return if labels.empty?
    @output << "(br_if #{labels.sample(@random).name} #{condition})\n"
  end

  private def condition : String
    "(i32.eqz (i32.and #{expression("i32", 1)} (i32.const #{@random.rand(1..3)})))"
  end

  private def call : Nil
    return if @functions.empty?
    function = @functions.sample(@random)
    code = "(call #{function.name} #{function.params.map { |type| expression(type, 2) }.join(' ')})"
    @output << (function.result ? "(drop #{code})\n" : "#{code}\n")
  end

  # Leaves the function in the middle.
  private def leaving : Nil
    skip = name("s")
    @output << "(block #{skip} (br_if #{skip} #{condition})\n(return #{@result.try { |type| expression(type, 2) }}))\n"
  end

  private def loop_(depth : Int32) : Nil
    label = name("l")
    plain = @plain
    @plain ||= @random.rand(2) == 0
    @output << "(loop #{label}\n"
    @output << "(call $burn)\n" if @random.rand(2) == 0
    @labels << Label.new(label, "loop")
    sequence(depth - 1, @random.rand(1..4))
    @labels.pop
    @output << again(label)
    # Many loops of LLVM are only left by branches.
    exits = @labels.select(&.type.nil?)
    if @random.rand(2) == 0 && !exits.empty?
      @output << "(br_if #{exits.sample(@random).name} #{condition})\n(br #{exits.sample(@random).name})\n"
    end
    @output << ")\n"
    @plain = plain
  end

  private def block(depth : Int32) : Nil
    label = name("b")
    @output << "(block #{label}\n"
    @labels << Label.new(label, nil)
    sequence(depth - 1, @random.rand(1..4))
    @labels.pop
    @output << ")\n"
  end

  private def table(depth : Int32) : Nil
    names = Array.new(@random.rand(1..4)) { name("c") }
    names.each { |label| @output << "(block #{label}\n" }
    @output << "(br_table #{(names + names.sample(2, @random)).join(' ')} (i32.and #{expression("i32", 2)} (i32.const 7)))"
    names.reverse_each do |label|
      @output << ")\n"
      sequence(depth - 1, @random.rand(0..2))
    end
  end

  # Raises after something that may allocate.
  private def raising(depth : Int32) : Nil
    skip = name("s")
    @output << "(block #{skip} (br_if #{skip} #{condition})\n"
    sequence(0, @random.rand(0..2))
    @output << "(throw $e #{expression("i32", 2)}))\n"
  end

  # Something with operands on the stack around it.
  private def deep(depth : Int32) : Nil
    types = Array.new(@random.rand(1..4)) { TYPES.sample(@random) }
    types.each { |type| @output << expression(type, 1) << '\n' }
    sequence(depth - 1, @random.rand(1..3))
    types.reverse_each do |type|
      indices = @locals.each_index.select { |i| @locals[i] == type }.to_a
      @output << (indices.empty? ? "drop\n" : "local.set #{indices.sample(@random)}\n")
    end
  end

  # Catches exceptions. One variable is only
  # needed if there is an exception.
  private def catching(depth : Int32) : Nil
    caught, done = name("h"), name("d")
    all = @random.rand(3) == 0
    kept = @random.rand(@locals.size)
    before, @kept = @kept, kept
    @output << "(local.set #{kept} #{expression(@locals[kept], 1)})\n"
    @output << "(block #{done}\n(block #{caught} #{all ? "" : "(result i32)"}\n(try_table #{all ? "(catch_all #{caught})" : "(catch $e #{caught})"}\n"
    sequence(depth - 1, @random.rand(1..4))
    raising(depth) if @random.rand(2) == 0
    @kept = before
    @output << ")\n(br #{done}))\n"
    @output << "(call $log)\n" unless all
    @output << log(@locals[kept], "(local.get #{kept})") << '\n'
    sequence(depth - 1, @random.rand(0..2))
    @output << ")\n(local.set #{kept} #{constant(@locals[kept])})\n"
  end

  # Returns code for a value.
  private def expression(type : String, depth : Int32) : String
    @budget -= 1
    choice = depth == 0 || @budget < 0 ? @random.rand(3) : @random.rand(12)
    case choice
    when 0, 1
      indices = @locals.each_index.select { |i| @locals[i] == type }.to_a
      indices.empty? ? constant(type) : "(local.get #{indices.sample(@random)})"
    when 2 then constant(type)
    when 3
      return constant(type) if @plain
      functions = @functions.select { |function| function.result == type }
      return constant(type) if functions.empty?
      function = functions.sample(@random)
      "(call #{function.name} #{function.params.map { |param| expression(param, depth - 1) }.join(' ')})"
    when 4
      return constant(type) if @plain || @leaves || !RESULTS.includes?(type)
      # Only functions that exist are called, and the number may be wrong.
      number = @random.rand(100) == 0 ? "(i32.const #{@random.rand(7)})" : @random.rand(2) == 0 ? "(i32.const #{TYPES.index!(type)})" : "(i32.add (i32.eq #{expression("i32", 0)} (i32.const 1234)) (i32.const #{TYPES.index!(type)}))"
      "(call_indirect (type $#{type}) #{expression("i32", depth - 1)} #{expression(type, depth - 1)} #{number})"
    when 5
      label = name("v")
      "(block #{label} (result #{type}) (br_if #{label} #{expression(type, depth - 1)} #{condition}) (drop) #{expression(type, depth - 1)})"
    when 6
      indices = @locals.each_index.select { |i| @locals[i] == type }.to_a
      indices.empty? ? constant(type) : "(local.tee #{indices.sample(@random)} #{expression(type, depth - 1)})"
    when 7
      type == "i32" ? "(i32.eqz #{expression("i32", depth - 1)})" : convert(type, depth)
    when 8
      "(select #{type == "v128" ? "(result v128)" : ""} #{expression(type, depth - 1)} #{expression(type, depth - 1)} #{condition})"
    else
      operation = case type
                  when "i32" then %w(i32.add i32.sub i32.xor i32.mul).sample(@random)
                  when "i64" then %w(i64.add i64.sub i64.xor i64.rotl).sample(@random)
                  when "f32" then %w(f32.add f32.sub f32.min).sample(@random)
                  when "f64" then %w(f64.add f64.sub f64.max).sample(@random)
                  else            %w(i32x4.add i8x16.sub v128.xor).sample(@random)
                  end
      "(#{operation} #{expression(type, depth - 1)} #{expression(type, depth - 1)})"
    end
  end

  private def convert(type : String, depth : Int32) : String
    value = expression("i32", depth - 1)
    case type
    when "i64"        then "(i64.extend_i32_s #{value})"
    when "f32", "f64" then "(#{type}.convert_i32_s #{value})"
    else                   "(i32x4.splat #{value})"
    end
  end

  private def constant(type : String) : String
    number = @random.rand(-9..9)
    type == "v128" ? "(v128.const i32x4 #{number} 2 3 #{@random.rand(99)})" : "(#{type}.const #{number})"
  end
end

# What a program did.
record Outcome, result : Int32?, error : String?, log : Array(Int32), interruptions : Int32, clean : Bool

def outcome(mod : Awsm::AST::Module, argument : Int32) : Outcome
  log = [] of Int32
  linker = Awsm::Runtime::Linker.new
  linker.define("env", "log", ->(value : Int32) { log << value; nil })
  instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod, linker)
  value = ->(name : String) { instance.export?(name).as(Awsm::Runtime::Global).value.as_i32 }
  result = begin
    instance.call("run", [Awsm::Value.i32(argument)])[0].as_i32
  rescue trap : Awsm::Error::Trap
    error = trap.message
    nil
  end
  # Everything that was saved has to be read again.
  Outcome.new(result, error, log, value.call("interruptions"), result.nil? || value.call("state") == 0 && value.call("frames") == 1024)
end

# How many functions a program needs if it is not interruptible. Otherwise, there are
# up to two of the runtime more, and one for each loop that was moved.
def used_functions(mod : Awsm::AST::Module) : Int32
  mod.exports.reject! &.name.starts_with?("__")
  Awsm::Opt::DeadCodeEliminationPass.new.run(mod)
  # Those without code only say something to the compiler.
  mod.functions.count { |function| !function.body.empty? }
end

seed = 1
count = 1000
show = false
OptionParser.parse do |parser|
  parser.on("--seed N", "the number of the first program") { |value| seed = value.to_i }
  parser.on("--count N", "how many programs to try") { |value| count = value.to_i }
  parser.on("--show", "only print the first program") { show = true }
end
abort Writer.new(seed).write if show

failures = 0
trapped = 0
moved = 0
interruptions = 0_i64
(seed...seed + count).each do |number|
  text = Writer.new(number).write
  original = Awsm::Text::Parser.parse(text)
  changed = Awsm::Text::Parser.parse(text)
  Awsm::Bindgen::Interruption.apply(changed)
  moved += Math.max(changed.functions.size - used_functions(Awsm::Text::Parser.parse(text)) - 2, 0)
  changed = Awsm::Binary::Parser.parse(Awsm::Binary::Encoder.encode(changed))
  {0, 1, 6}.each do |argument|
    expected, actual = outcome(original, argument), outcome(changed, argument)
    interruptions += actual.interruptions
    trapped += 1 if expected.result.nil?
    next if expected.result == actual.result && expected.error == actual.error && expected.log == actual.log && actual.clean
    failures += 1
    puts "program #{number}, argument #{argument}: #{expected.error || expected.result} and #{expected.log.size} logged, but interrupted #{actual.interruptions} times: #{actual.error || actual.result} and #{actual.log.size} logged#{actual.clean ? "" : ", and something is left"}"
  end
rescue error
  failures += 1
  puts "program #{number}: #{error.class}: #{error.message}"
end
puts "#{count} programs, #{interruptions} interruptions, at least #{moved} loops moved, #{trapped} runs that trap, #{failures} failures"
exit 1 if failures > 0 || interruptions == 0 || moved == 0
