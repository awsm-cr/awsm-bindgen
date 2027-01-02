module Awsm::Bindgen
  # :nodoc:
  # Makes a program interruptible, so that it can have fibers and collect garbage.
  #
  # Both need something that WebAssembly does not offer everywhere. Fibers have to
  # leave functions and to continue in them later. A garbage collector has to
  # know what variables refer to, but engines do not tell. So functions get the
  # ability to put their variables and position into memory, to return to whoever
  # started them, and to continue from memory. See `Rewriter` for how they do that.
  #
  # The runtime of the bindings says when. These are its functions, which are
  # exported for that, and replaced here:
  #
  # * `__awsm_switch` and `__awsm_collect` interrupt everything up to the closest
  #   caller that uses `__awsm_boundary`, to run another fiber or to collect
  #   garbage. That caller can continue it by calling the same function again.
  # * `__awsm_quiet` is the same for callers that do not let anything interrupt what they
  #   call, so that this needs no safepoints because of them.
  # * `__awsm_allocates` is used by functions that allocate memory for an object.
  # * `__awsm_safepoint` is called every now and then while a program allocates, if
  #   `__awsm_due` is not 0, and may collect garbage. It is not a marker like the others,
  #   but `Program` adds the calls.
  # * `__awsm_once` runs an initializer, and `__awsm_once_uninterrupted` does the same
  #   for functions that cannot be interrupted.
  # * `__awsm_held` is not 0 while garbage must not be collected.
  # * `__awsm_overflow` is called when a stack is too small.
  #
  # Only functions that may be interrupted change. See `Program` for which these are.
  class Interruption
    # The state while functions are being left.
    LEAVING = -1

    # What functions need for that: 0 normally, `LEAVING`, or while functions are
    # continued, the number of the call to continue with; the end of the variables
    # that have been saved; the lowest address for the stack; whether safepoints
    # have something to do, which includes that functions are continued; the address of
    # the stack; and the function to call if it is too small.
    record Globals, state : UInt32, frames : UInt32, limit : UInt32, due : UInt32, stack_pointer : UInt32, overflow : UInt32

    # What programs with the runtime have.
    private RUNTIME = "__awsm_boundary"

    # Export name of the interruption state global.
    private STATE = "__awsm_state"

    # Export name of the global holding the end address of constant data.
    private CONSTANTS = "__awsm_constants"

    # Export name of the global that suppresses GC while non-zero.
    private HELD = "__awsm_held"

    # Export name of the linear-memory stack pointer global.
    private STACK_POINTER = "__stack_pointer"

    # What the linker has to export.
    EXPORTS = {"__awsm_state", "__awsm_frames", "__awsm_limit", "__awsm_due", CONSTANTS, HELD, STACK_POINTER}

    # Shorthand for `AST::Instruction`.
    private alias Instruction = AST::Instruction

    # Shorthand for `AST::Opcode`.
    private alias Op = AST::Opcode

    # Changes a module, unless it does not have the runtime. Raises `BuildError` if the
    # result is not valid, so that this does not depend on who uses the module.
    def self.apply(module mod : AST::Module) : Nil
      new(mod).apply if mod.exports.any?(&.name.== RUNTIME)
      Validation::Validator.validate(mod)
    rescue error : Error::ValidationError
      raise BuildError.new("the program is not valid: #{error.message}")
    end

    @globals : Globals

    # Creates an interruption pass for *module*, locating all required runtime
    # globals and the stack-overflow handler export.
    private def initialize(@module : AST::Module)
      @globals = Globals.new(global(STATE), global("__awsm_frames"), global("__awsm_limit"), global("__awsm_due"), global(STACK_POINTER), export("__awsm_overflow", :function))
    end

    # Tells the garbage collector where constant data ends.
    private def tell_constants : Nil
      export = @module.exports.find(&.name.== CONSTANTS) || return
      index = export.index - @module.import_global_count
      value = [AST::I32ConstInstruction.new(Constants.end(@module).to_i32!)] of Instruction
      @module.globals[index] = AST::Global.new(@module.globals[index].global_type, value)
    end

    # Returns the global index exported under *name*, or raises `BuildError`.
    private def global(name : String) : UInt32
      export(name, :global)
    end

    # Returns the index of the export matching *name* and *kind*, or raises
    # `BuildError`.
    private def export(name : String, kind : ::Awsm::Types::ExternalKind) : UInt32
      @module.exports.find { |export| export.name == name && export.kind == kind }.try(&.index) || raise BuildError.new("the program does not have #{name}")
    end

    # Runs the full interruption transformation on the module: records constant
    # data bounds, inserts safepoints and holds, outlines non-interruptible loops,
    # inserts stack-overflow checks, rewrites interruptible functions, strips
    # internal `__awsm*` exports, and eliminates dead code.
    protected def apply : Nil
      tell_constants
      program = Program.new(@module, @globals.due, @module.exports.find(&.name.== HELD).try(&.index))
      imports = @module.import_func_count
      loops = [] of AST::Function
      first = imports + @module.functions.size
      @module.functions.map_with_index! do |function, i|
        index = imports + i
        function = AST::Function.new(function.type_idx, function.locals + program.added(index), program.body(index))
        calls = program.interruptible_calls(index)
        unless calls.empty?
          count = loops.size
          body = Outliner.new(@module, loops, first, function, program.flow(index), calls).outline
          (count...loops.size).each { |k| loops[k] = prepare(loops[k], loops[k].body, index, program) }
        end
        function = prepare(function, body || function.body, index, program)
        index == @globals.overflow ? function : AST::Function.new(function.type_idx, function.locals, check_stack(function.body))
      end
      # These come from functions that can be interrupted.
      @module.functions.concat(loops)

      context = Validation::ModuleContext.new(@module, ::Awsm::Types::TypeRegistry.new.resolve(@module.types))
      @module.functions.first(first - imports).each_with_index do |function, i|
        index = imports + i
        calls = program.interruptible_calls(index)
        next if calls.empty?
        @module.functions[i] = Rewriter.new(@module, context, @globals, program, function, program.flow(index), calls).rewrite
      end
      @module.exports.reject! { |export| export.name.starts_with?("__awsm") || export.name == STACK_POINTER }
      Opt::DeadCodeEliminationPass.new.run(@module)
    end

    # Returns a copy of *function* whose *body* has been cleaned up by
    # `#prepare(body, index, program)`.
    private def prepare(function : AST::Function, body : AST::Expression, index : UInt32, program : Program) : AST::Function
      AST::Function.new(function.type_idx, function.locals, prepare(body, index, program))
    end

    # Replaces calls that say something to the compiler, and removes what is not reached.
    private def prepare(body : AST::Expression, index : UInt32, program : Program) : AST::Expression
      output = AST::Expression.new(body.size)
      body.each do |instruction|
        case instruction
        when AST::BlockInstruction
          output << AST::BlockInstruction.new(instruction.opcode, instruction.block_type, prepare(instruction.body, index, program))
        when AST::TryTableInstruction
          output << AST::TryTableInstruction.new(instruction.block_type, instruction.catches, prepare(instruction.body, index, program))
        when AST::CallInstruction
          next if program.marker?(instruction.func_idx)
          function = program.replacement(index, instruction.func_idx)
          output << (function == instruction.func_idx ? instruction : AST::CallInstruction.new(function))
        else
          output << instruction
          break if leaves?(instruction)
        end
      end
      output
    end

    # Whether what follows an instruction is not reached.
    private def leaves?(instruction : Instruction) : Bool
      instruction.opcode.in?(Op::Br, Op::BrTable, Op::Return, Op::Unreachable, Op::Throw, Op::ThrowRef)
    end

    # Adds a check after the function has taken its part of the stack:
    #
    # ```text
    # global.get $__stack_pointer
    # i32.const 32
    # i32.sub
    # local.tee 1
    # global.set $__stack_pointer
    # ```
    private def check_stack(body : AST::Expression) : AST::Expression
      body.each_with_index do |instruction, i|
        next unless i >= 2 && instruction.is_a?(AST::VarInstruction) && instruction.opcode.global_set? && instruction.index == @globals.stack_pointer
        address = body[i - 1]
        return body unless address.is_a?(AST::VarInstruction) && address.opcode.local_tee? && body[i - 2].opcode.i32_sub?
        check = [
          AST::VarInstruction.new(Op::LocalGet, address.index), AST::VarInstruction.new(Op::GlobalGet, @globals.limit),
          AST::SimpleInstruction.new(Op::I32LtU),
          AST::IfInstruction.new(AST::BlockType.empty, [AST::CallInstruction.new(@globals.overflow)] of Instruction, [] of Instruction),
        ]
        return body[0..i] + check + body[i + 1..]
      end
      body
    end
  end
end

require "./interruption/*"
