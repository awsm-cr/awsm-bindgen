module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Moves loops of a function that can be interrupted to functions of their own,
    # unless they can be interrupted themselves.
    #
    # Engines have to take into account that such a function may continue in many
    # places, and generate worse code for all of it. That does not matter much, except
    # in loops. This way, they stay as they are:
    #
    # ```text
    # block                    block
    #   loop                     local.get 0
    #     ...                    local.get 1
    #     br_if 1                call $loop      (returns 1 for the branch)
    #     ...                    local.set 1
    #   end                      br_if 0
    # end                      end
    # ```
    #
    # The new function gets the variables that the loop reads, and returns those that it
    # changes, as far as they are needed afterwards, after the number of the way out.
    class Outliner
      # Shorthand for `AST::Instruction`.
      private alias Instruction = AST::Instruction

      # Shorthand for `AST::Expression`.
      private alias Expression = AST::Expression

      # Shorthand for `AST::Opcode`.
      private alias Op = AST::Opcode

      # Shorthand for `Awsm::Types::ValueType`.
      private alias Type = ::Awsm::Types::ValueType

      # What the loop is made of: the variables that it uses, and the labels outside
      # that it branches to, by their depth where the loop is.
      private class Uses
        # Local indices read inside the loop.
        getter read = Set(UInt32).new

        # Local indices written inside the loop.
        getter written = Set(UInt32).new

        # Outer branch target depths exited to by the loop, in discovery order.
        getter labels = [] of UInt32

        # Whether it does something that a function of its own could not do.
        property? fixed = false
      end

      @locals : Array(Type)
      @results : Array(Type)
      @long : Bool

      # `functions` is where new functions are added, whose indices start at `first`.
      def initialize(@module : AST::Module, @functions : Array(AST::Function), @first : UInt32,
                     function : AST::Function, @flow : Flow, calls : Set(Int32))
        type = @module.types.func_type(function.type_idx)
        @locals = type.params.types + function.locals
        @results = type.results.types
        @body = function.body
        @calls = Set(UInt64).new
        calls.each { |call| @calls << @flow.calls[call].object_id }
        @loops = {} of UInt64 => Int32
        @flow.loops.each_with_index { |found, i| @loops[found.instruction.object_id] = i }
        # Whether the function can be interrupted in a loop.
        @long = @flow.blocks.each_with_index.any? do |block, i|
          block.events.any? { |event| event.action.call? && calls.includes?(event.index.to_i) } && !@flow.loop_of(i).nil?
        end
        # What is around the current instruction.
        @around = [] of Instruction
      end

      # Returns the new code of the function.
      def outline : Expression
        outline(@body)
      end

      # Recursively walks *body*, replacing worthwhile non-interruptible loops with
      # calls to newly outlined helper functions.
      private def outline(body : Expression) : Expression
        output = Expression.new(body.size)
        body.each do |instruction|
          next if loop?(instruction) && worthwhile?(instruction) && replace(instruction, output)
          @around << instruction
          output << case instruction
          when AST::BlockInstruction
            AST::BlockInstruction.new(instruction.opcode, instruction.block_type, outline(instruction.body))
          when AST::TryTableInstruction
            AST::TryTableInstruction.new(instruction.block_type, instruction.catches, outline(instruction.body))
          else
            instruction
          end
          @around.pop
        end
        output
      end

      # Returns `true` if *instruction* is a WebAssembly `loop` block.
      private def loop?(instruction : Instruction) : Bool
        instruction.is_a?(AST::BlockInstruction) && instruction.opcode.loop?
      end

      # Whether a loop probably takes so long that calling a function for it does not
      # matter: if there are loops in it, or if it is one of several in a function that
      # takes long itself.
      private def worthwhile?(instruction : Instruction) : Bool
        @long && @around.none? { |outer| loop?(outer) } || instruction.is_a?(AST::BlockInstruction) && nested?(instruction.body)
      end

      # Returns `true` if *body* contains at least one nested `loop` instruction.
      private def nested?(body : Expression) : Bool
        body.any? do |instruction|
          case instruction
          when AST::BlockInstruction    then loop?(instruction) || nested?(instruction.body)
          when AST::TryTableInstruction then nested?(instruction.body)
          end
        end
      end

      # Replaces a loop with a call, if possible.
      private def replace(instruction : Instruction, output : Expression) : Bool
        # What is not in the flow is not reached.
        number = @loops[instruction.object_id]?
        return false unless number && instruction.is_a?(AST::BlockInstruction) && instruction.block_type.kind.empty?
        uses = Uses.new
        find_uses(instruction.body, 1, uses)
        return false if uses.fixed? || uses.labels.any? { |label| !plain?(label) }
        changed = changed(number, uses) || return false
        start = @flow.loops[number].start
        params = (uses.read.to_a | changed).select { |local| @flow.live?(local, start) }
        ends = @flow.ends?(number)
        output.concat(params.map { |local| get(local) })
        output << AST::CallInstruction.new(add(instruction, params, changed, uses.labels, ends))
        changed.reverse_each { |local| output << AST::VarInstruction.new(Op::LocalSet, local) }
        leave(output, uses.labels, ends)
        true
      end

      # Whether a branch to a label takes no values with it.
      private def plain?(label : UInt32) : Bool
        case target = @around[-1 - label.to_i]?
        when AST::BlockInstruction, AST::TryTableInstruction then target.block_type.kind.empty?
        else                                                      @results.empty?
        end
      end

      # `depth` is the number of blocks of the loop that are around the code.
      private def find_uses(body : Expression, depth : Int32, uses : Uses) : Nil
        body.each do |instruction|
          case instruction
          when AST::VarInstruction
            case instruction.opcode
            when .local_get?              then uses.read << instruction.index
            when .local_set?, .local_tee? then uses.written << instruction.index
            end
          when AST::CallInstruction, AST::CallIndirectInstruction
            uses.fixed = true if @calls.includes?(instruction.object_id)
          when AST::BlockInstruction
            find_uses(instruction.body, depth + 1, uses)
          when AST::TryTableInstruction
            uses.fixed = true if instruction.catches.any? { |clause| clause.label_idx >= depth }
            find_uses(instruction.body, depth + 1, uses)
          when AST::BrInstruction
            find_label(instruction.label_idx, depth, uses)
          when AST::BrTableInstruction
            instruction.labels.each { |label| find_label(label, depth, uses) }
            find_label(instruction.default_label, depth, uses)
          else
            uses.fixed = true if instruction.opcode.return?
          end
        end
      end

      # Records *label* in *uses* if it targets a block outside the loop at *depth*.
      private def find_label(label : UInt32, depth : Int32, uses : Uses) : Nil
        return if label < depth
        outside = label - depth
        uses.labels << outside unless uses.labels.includes?(outside)
      end

      # The variables with a new value after the loop. Returns nil if one is needed where
      # an exception is caught, as it would be lost.
      private def changed(number : Int32, uses : Uses) : Array(UInt32)?
        changed = Set(UInt32).new
        @flow.after(number).each do |block|
          uses.written.each do |local|
            next unless @flow.live?(local, block)
            return if @flow.catches.includes?(block)
            changed << local
          end
        end
        changed.to_a
      end

      # Adds a function for a loop, and returns its index.
      private def add(instruction : AST::BlockInstruction, params : Array(UInt32), changed : Array(UInt32), labels : Array(UInt32), ends : Bool) : UInt32
        renamed = {} of UInt32 => UInt32
        locals = [] of Type
        params.each { |local| renamed[local] = renamed.size.to_u32 }
        body = [AST::BlockInstruction.new(Op::Loop, instruction.block_type, rename(instruction.body, 1, renamed, locals, labels))] of Instruction
        results = changed.map { |local| @locals[local] }
        numbered = labels.size + (ends ? 1 : 0) > 1
        results.unshift(Type::I32) if numbered
        # Each way out is the end of a block, but the first one that of the loop.
        way = 0
        finish = -> do
          body << AST::I32ConstInstruction.new(way) if numbered
          changed.each { |local| body << get(rename(local, renamed, locals)) }
          body << AST::SimpleInstruction.new(Op::Return)
        end
        ends ? finish.call : body << AST::SimpleInstruction.new(Op::Unreachable)
        labels.each do
          way += 1
          body = [AST::BlockInstruction.new(Op::Block, AST::BlockType.empty, body)] of Instruction
          finish.call
        end
        type = @module.types.intern(::Awsm::Types::FuncType.new(params.map { |local| @locals[local] }, results))
        @functions << AST::Function.new(type, locals, body)
        @first + @functions.size - 1
      end

      # Continues where the loop wanted to.
      private def leave(output : Expression, labels : Array(UInt32), ends : Bool) : Nil
        if !ends
          if labels.size <= 1
            output << (labels.empty? ? AST::SimpleInstruction.new(Op::Unreachable) : AST::BrInstruction.new(Op::Br, labels[0]))
          else
            output << AST::BrTableInstruction.new([labels[0]] + labels, labels[0])
          end
        elsif labels.size == 1
          output << AST::BrInstruction.new(Op::BrIf, labels[0])
        elsif labels.size > 1
          # The number is a result, so it has to be given to the block.
          number = @module.types.intern(::Awsm::Types::FuncType.new([Type::I32], [] of Type))
          table = AST::BrTableInstruction.new([0_u32] + labels.map { |label| label + 1 }, 0_u32)
          output << AST::BlockInstruction.new(Op::Block, AST::BlockType.type_idx(number), [table] of Instruction)
        end
      end

      # Maps original *local* to its index in the outlined function, allocating a new
      # local in *locals* if it has not been mapped yet.
      private def rename(local : UInt32, renamed : Hash(UInt32, UInt32), locals : Array(Type)) : UInt32
        renamed[local] ||= begin
          locals << @locals[local]
          renamed.size.to_u32
        end
      end

      # Clones *body* for an outlined loop function, remapping local indices through
      # *renamed* and redirecting branches past *depth* to the synthetic exit blocks
      # corresponding to *labels*.
      private def rename(body : Expression, depth : Int32, renamed : Hash(UInt32, UInt32), locals : Array(Type), labels : Array(UInt32)) : Expression
        relocate = ->(label : UInt32) { label < depth ? label : (depth + labels.index!(label - depth)).to_u32 }
        body.map do |instruction|
          case instruction
          when AST::VarInstruction
            next instruction unless instruction.opcode.in?(Op::LocalGet, Op::LocalSet, Op::LocalTee)
            AST::VarInstruction.new(instruction.opcode, rename(instruction.index, renamed, locals))
          when AST::BlockInstruction
            AST::BlockInstruction.new(instruction.opcode, instruction.block_type, rename(instruction.body, depth + 1, renamed, locals, labels))
          when AST::TryTableInstruction
            AST::TryTableInstruction.new(instruction.block_type, instruction.catches, rename(instruction.body, depth + 1, renamed, locals, labels))
          when AST::BrInstruction
            AST::BrInstruction.new(instruction.opcode, relocate.call(instruction.label_idx))
          when AST::BrTableInstruction
            AST::BrTableInstruction.new(instruction.labels.map { |label| relocate.call(label) }, relocate.call(instruction.default_label))
          else
            instruction
          end.as(Instruction)
        end
      end

      # Builds a `local.get` instruction for *local*.
      private def get(local : UInt32) : Instruction
        AST::VarInstruction.new(Op::LocalGet, local)
      end
    end
  end
end
