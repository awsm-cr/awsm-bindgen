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
  # * `__awsm_unswitchable` is used by functions during which other fibers must not
  #   run.
  # * `__awsm_bounded` is used by functions that allocate a little at most, or not
  #   often. Before an exception is raised, garbage does not have to be collected for
  #   them.
  # * `__awsm_overflow` is called when a stack is too small.
  #
  # Only functions that may be interrupted change, but that is what most of a Crystal
  # program does: almost everything allocates memory.
  class Interruption
    # The state while functions are being left.
    LEAVING = -1

    # What functions need for that: 0 normally, `LEAVING`, or while functions are
    # continued, the number of the call to continue with; the end of the variables
    # that have been saved; the lowest address for the stack; whether collecting
    # garbage must wait; the address of the stack; and the function to call if it
    # is too small.
    record Globals, state : UInt32, frames : UInt32, limit : UInt32, quiet : UInt32, stack_pointer : UInt32, overflow : UInt32

    # What programs with the runtime have.
    private RUNTIME = "__awsm_boundary"

    private STATE         = "__awsm_state"
    private STACK_POINTER = "__stack_pointer"

    # What the linker has to export.
    EXPORTS = {"__awsm_state", "__awsm_frames", "__awsm_limit", "__awsm_quiet", STACK_POINTER}

    private alias Instruction = AST::Instruction
    private alias Op = AST::Opcode

    # Changes a module, unless it does not have the runtime.
    def self.apply(module mod : AST::Module) : Nil
      return unless mod.exports.any?(&.name.== RUNTIME)
      new(mod).apply
    end

    @globals : Globals

    private def initialize(@module : AST::Module)
      @globals = Globals.new(global(STATE), global("__awsm_frames"), global("__awsm_limit"), global("__awsm_quiet"), global(STACK_POINTER), export("__awsm_overflow", :function))
    end

    private def global(name : String) : UInt32
      export(name, :global)
    end

    private def export(name : String, kind : ::Awsm::Types::ExternalKind) : UInt32
      @module.exports.find { |export| export.name == name && export.kind == kind }.try(&.index) || raise BuildError.new("the program does not have #{name}")
    end

    protected def apply : Nil
      program = Program.new(@module)
      context = Validation::ModuleContext.new(@module, ::Awsm::Types::TypeRegistry.new.resolve(@module.types))
      imports = @module.import_func_count
      @module.functions.map_with_index! do |function, i|
        index = imports + i
        calls = program.interruptible_calls(index)
        # Where the function keeps whether garbage could be collected when it was called.
        quiet = resumes?(function.body) ? (@module.types.func_type(function.type_idx).params.types.size + function.locals.size).to_u32 : nil
        locals = quiet ? function.locals + [::Awsm::Types::ValueType::I32] : function.locals
        function = AST::Function.new(function.type_idx, locals, prepare(function, index, program, quiet))
        function = Rewriter.new(@module, context, @globals, program, function, program.flow(index), calls).rewrite unless calls.empty?
        quiet ? remember(function, quiet) : function
      end
      @module.exports.reject! { |export| export.name.starts_with?("__awsm") || export.name == STACK_POINTER }
      Opt::DeadCodeEliminationPass.new.run(@module)
    end

    # Whether a function catches exceptions, after which garbage can be collected again.
    private def resumes?(body : AST::Expression) : Bool
      body.each_with_index.any? do |instruction, i|
        case instruction
        when AST::BlockInstruction, AST::TryTableInstruction then resumes?(instruction.body)
        else                                                      resumes?(body, i)
        end
      end
    end

    private def resumes?(body : AST::Expression, i : Int32) : Bool
      zero, set = body[i], body[i + 1]?
      zero.is_a?(AST::I32ConstInstruction) && zero.value == 0 && set.is_a?(AST::VarInstruction) && set.opcode.global_set? && set.index == @globals.quiet
    end

    # Callers that must not be interrupted rely on that until the exception that they
    # are about to raise is caught, not one that is raised and caught meanwhile. So
    # catching restores what was the case when the function was called. If it is
    # continued, that is not needed: then it was interrupted, so it may be.
    private def remember(function : AST::Function, quiet : UInt32) : AST::Function
      start = [AST::VarInstruction.new(Op::GlobalGet, @globals.quiet), AST::VarInstruction.new(Op::LocalSet, quiet)] of Instruction
      AST::Function.new(function.type_idx, function.locals, start + function.body)
    end

    # Checks the size of the stack, says where collecting garbage must wait, and
    # removes what is not reached.
    private def prepare(function : AST::Function, index : UInt32, program : Program, quiet : UInt32?) : AST::Expression
      deferring = Set(UInt64).new
      calls = program.flow(index).calls
      program.deferring_calls(index).each { |call| deferring << calls[call].object_id }
      body = prepare(function.body, deferring, program, quiet)
      index == @globals.overflow ? body : check_stack(body)
    end

    private def prepare(body : AST::Expression, deferring : Set(UInt64), program : Program, quiet : UInt32?) : AST::Expression
      output = AST::Expression.new(body.size)
      body.each_with_index do |instruction, i|
        case instruction
        when AST::BlockInstruction
          output << AST::BlockInstruction.new(instruction.opcode, instruction.block_type, prepare(instruction.body, deferring, program, quiet))
        when AST::TryTableInstruction
          output << AST::TryTableInstruction.new(instruction.block_type, instruction.catches, prepare(instruction.body, deferring, program, quiet))
        when AST::CallInstruction
          next if program.marker?(instruction.func_idx)
          if deferring.includes?(instruction.object_id)
            next if program.leaf(instruction.func_idx)
            defer(output)
          end
          output << instruction
        when AST::CallIndirectInstruction
          defer(output) if deferring.includes?(instruction.object_id)
          output << instruction
        else
          output << (quiet && resumes?(body, i) ? AST::VarInstruction.new(Op::LocalGet, quiet) : instruction)
          break if leaves?(instruction)
        end
      end
      output
    end

    # Whether what follows an instruction is not reached.
    private def leaves?(instruction : Instruction) : Bool
      instruction.opcode.in?(Op::Br, Op::BrTable, Op::Return, Op::Unreachable, Op::Throw, Op::ThrowRef)
    end

    private def defer(output : AST::Expression) : Nil
      output << AST::I32ConstInstruction.new(1) << AST::VarInstruction.new(Op::GlobalSet, @globals.quiet)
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
