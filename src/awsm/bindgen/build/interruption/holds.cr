module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Keeps garbage from being collected while something is on its way to raise an exception.
    #
    # The message of an exception may take some work, which allocates memory in loops.
    # Were the functions that raise it interruptible because of that, most of a
    # program would be, for the sake of what hardly ever happens. Instead, a global
    # variable says that nothing is collected during such a call.
    #
    # The calls end with an exception themselves at times. So functions that rescue one
    # set the variable to what it was when they were called.
    class Holds
      # Shorthand for `AST::Instruction`.
      private alias Instruction = AST::Instruction

      # Shorthand for `AST::Opcode`.
      private alias Op = AST::Opcode

      # The variables that were added to the function.
      getter locals = [] of ::Awsm::Types::ValueType

      # `held` is the global variable, and `count` the number of variables of the function.
      def initialize(@held : UInt32, @count : Int32)
        @labels = [] of UInt64
        @landings = Set(UInt64).new
      end

      # Holds the given calls.
      def hold(body : AST::Expression, calls : Set(UInt64)) : AST::Expression
        return body if calls.empty?
        before = add_local
        map(body) do |instruction, _, output|
          next output << instruction unless calls.includes?(instruction.object_id)
          output << global(Op::GlobalGet) << local(Op::LocalSet, before)
          output << AST::I32ConstInstruction.new(1) << global(Op::GlobalSet)
          output << instruction
          output << local(Op::LocalGet, before) << global(Op::GlobalSet)
        end
      end

      # Restores the variable where exceptions end up. `start` is how many instructions
      # have to stay first.
      def restore(body : AST::Expression, start : Int32) : AST::Expression
        @labels << body.object_id
        find_landings(body)
        before = add_local
        restore = [local(Op::LocalGet, before), global(Op::GlobalSet)]
        output = map(body) do |instruction, original, output|
          landing = @landings.includes?(original.object_id)
          if landing && instruction.is_a?(AST::BlockInstruction) && instruction.opcode.loop?
            instruction = AST::BlockInstruction.new(instruction.opcode, instruction.block_type, restore + instruction.body)
            landing = false
          end
          output << instruction
          output.concat(restore) if landing
        end
        raise BuildError.new("the program catches an exception with the end of a function, which is not supported") if @landings.includes?(body.object_id)
        output[0, start] + [global(Op::GlobalGet), local(Op::LocalSet, before)] + output[start..]
      end

      # Allocates a new `i32` local variable to save the prior hold state and
      # returns its index.
      private def add_local : UInt32
        @locals << ::Awsm::Types::ValueType::I32
        (@count + @locals.size - 1).to_u32
      end

      # Scans *body* for `try_table` catch clauses and records their target blocks
      # in `@landings`.
      private def find_landings(body : AST::Expression) : Nil
        body.each do |instruction|
          case instruction
          when AST::BlockInstruction
            find_landings(instruction, instruction.body)
          when AST::TryTableInstruction
            instruction.catches.each { |clause| @landings << @labels[@labels.size - 1 - clause.label_idx] }
            find_landings(instruction, instruction.body)
          end
        end
      end

      # Pushes *block* onto the label stack while scanning *body* for catch targets.
      private def find_landings(block : Instruction, body : AST::Expression) : Nil
        @labels << block.object_id
        find_landings(body)
        @labels.pop
      end

      # Yields each instruction, which has changed if it is a block, what it was before,
      # and where it goes.
      private def map(body : AST::Expression, &block : Instruction, Instruction, AST::Expression -> _) : AST::Expression
        output = AST::Expression.new(body.size)
        body.each do |instruction|
          changed = case instruction
                    when AST::BlockInstruction
                      AST::BlockInstruction.new(instruction.opcode, instruction.block_type, map(instruction.body, &block))
                    when AST::TryTableInstruction
                      AST::TryTableInstruction.new(instruction.block_type, instruction.catches, map(instruction.body, &block))
                    else
                      instruction
                    end
          block.call(changed, instruction, output)
        end
        output
      end

      # Builds a variable instruction accessing the `@held` global with *opcode*.
      private def global(opcode : Op) : Instruction
        AST::VarInstruction.new(opcode, @held).as(Instruction)
      end

      # Builds a variable instruction accessing local *index* with *opcode*.
      private def local(opcode : Op, index : UInt32) : Instruction
        AST::VarInstruction.new(opcode, index).as(Instruction)
      end
    end
  end
end
