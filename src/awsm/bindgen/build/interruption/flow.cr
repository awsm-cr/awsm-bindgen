require "bit_array"

module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # The control flow of a function: blocks of instructions that run one after the
    # other, and where each may continue.
    class Flow
      private alias Instruction = AST::Instruction

      # What a block does that matters: a local that is read or written, or a call.
      enum Action
        Read
        Write
        Call
      end

      record Event, action : Action, index : UInt32

      # :nodoc:
      class Block
        getter events = [] of Event
        getter successors = [] of Int32

        # Whether nothing comes after the block, because it traps or throws.
        property? stops = false
      end

      # The first block is where the function starts.
      getter blocks = [] of Block

      # Calls in the order in which they are in the code. Events have their indices.
      getter calls = [] of Instruction

      @current : Block?

      # Where branches go, from the outermost block, and where exceptions go.
      @labels = [] of Int32
      @handlers = [] of Array(Int32)

      def initialize(body : AST::Expression)
        @blocks << Block.new
        @blocks << Block.new
        @current = @blocks[0]
        @labels << 1
        visit(body)
        continue(1)
      end

      # Visits a sequence of instructions as far as it can be reached.
      private def visit(body : AST::Expression) : Nil
        body.each do |instruction|
          visit(instruction)
          break unless @current
        end
      end

      private def visit(instruction : Instruction) : Nil
        case instruction
        when AST::VarInstruction
          case instruction.opcode
          when .local_get?              then event(:read, instruction.index)
          when .local_set?, .local_tee? then event(:write, instruction.index)
          end
        when AST::CallInstruction, AST::CallIndirectInstruction
          event(:call, @calls.size.to_u32)
          @calls << instruction
          return if @handlers.empty?
          raise_to_handlers
          start(add)
        when AST::BlockInstruction
          instruction.opcode.loop? ? visit_loop(instruction) : visit_block(instruction.body)
        when AST::TryTableInstruction
          @handlers << instruction.catches.map { |clause| label(clause.label_idx) }
          visit_block(instruction.body)
          @handlers.pop
        when AST::BrInstruction
          continue(label(instruction.label_idx))
          instruction.opcode.br_if? ? start(add) : leave
        when AST::BrTableInstruction
          (instruction.labels + [instruction.default_label]).uniq!.each { |index| continue(label(index)) }
          leave
        when AST::SimpleInstruction
          visit_simple(instruction)
        when AST::ThrowInstruction
          raise_to_handlers
          stop
        when AST::IfInstruction, AST::ReturnCallInstruction, AST::ReturnCallIndirectInstruction, AST::CallRefInstruction, AST::ReturnCallRefInstruction
          # LLVM does not generate these.
          raise BuildError.new("the program has a `#{instruction.name}`, which is not supported")
        end
      end

      private def visit_simple(instruction : Instruction) : Nil
        case instruction.opcode
        when .return?
          continue(1)
          leave
        when .throw_ref?
          raise_to_handlers
          stop
        when .unreachable? then stop
        end
      end

      private def visit_loop(instruction : AST::BlockInstruction) : Nil
        header = add
        start(header)
        @labels << header
        visit(instruction.body)
        @labels.pop
      end

      private def visit_block(body : AST::Expression) : Nil
        exit = add
        @labels << exit
        visit(body)
        @labels.pop
        # Even if the end is not reached, branches may lead there. If none do, nothing
        # is known to be alive there.
        start(exit)
      end

      private def add : Int32
        @blocks << Block.new
        @blocks.size - 1
      end

      private def label(index : UInt32) : Int32
        @labels[@labels.size - 1 - index]
      end

      private def event(action : Action, index : UInt32) : Nil
        @current.try(&.events.<< Event.new(action, index))
      end

      # Adds a block to those that the current one may continue with.
      private def continue(block : Int32) : Nil
        successors = (@current || return).successors
        successors << block unless successors.includes?(block)
      end

      # Makes a block the current one, which the one before continues with.
      private def start(block : Int32) : Nil
        continue(block)
        @current = @blocks[block]
      end

      private def raise_to_handlers : Nil
        @handlers.each &.each { |handler| continue(handler) }
      end

      private def leave : Nil
        @current = nil
      end

      private def stop : Nil
        @current.try(&.stops=(true))
        leave
      end

      # Which blocks lead to a trap or an exception in any case, and without
      # repeating anything.
      getter doomed : BitArray do
        doomed = BitArray.new(@blocks.size)
        left = @blocks.map(&.successors.size)
        pending = [] of Int32
        @blocks.each_with_index { |block, i| pending << i if block.stops? && block.successors.empty? }
        while index = pending.pop?
          next if doomed[index]
          doomed[index] = true
          predecessors[index].each { |other| pending << other if (left[other] -= 1) == 0 }
        end
        doomed
      end

      getter predecessors : Array(Array(Int32)) do
        predecessors = Array.new(@blocks.size) { [] of Int32 }
        @blocks.each_with_index { |block, i| block.successors.each { |other| predecessors[other] << i } }
        predecessors
      end

      # Which blocks may run more than once in a call of the function: those that are
      # left without the ones that come before or after all cycles.
      getter repeated : BitArray do
        repeated = BitArray.new(@blocks.size, true)
        successors = @blocks.map(&.successors)
        trim(repeated, predecessors, successors)
        trim(repeated, successors, predecessors)
        repeated
      end

      # Removes blocks with nothing before them, again and again.
      private def trim(remaining : BitArray, before : Array(Array(Int32)), after : Array(Array(Int32))) : Nil
        left = before.map(&.size)
        pending = left.each_index.select { |i| left[i] == 0 }.to_a
        while index = pending.pop?
          remaining[index] = false
          after[index].each { |other| pending << other if (left[other] -= 1) == 0 }
        end
      end

      # The locals whose values are needed after one of the given calls.
      def live_after(calls : Set(Int32), locals : Int32) : BitArray
        live = solve(locals)
        result = BitArray.new(locals)
        @blocks.each_with_index do |block, i|
          next unless block.events.any? { |event| event.action.call? && calls.includes?(event.index.to_i) }
          current = BitArray.new(locals)
          block.successors.each { |other| merge(current, live[other]) }
          block.events.reverse_each do |event|
            case event.action
            in .read?  then current[event.index] = true
            in .write? then current[event.index] = false
            in .call?  then merge(result, current) if calls.includes?(event.index.to_i)
            end
          end
        end
        result
      end

      # The locals whose values are needed at the start of each block.
      private def solve(locals : Int32) : Array(BitArray)
        live = @blocks.map { BitArray.new(locals) }
        queued = BitArray.new(@blocks.size, true)
        pending = Deque.new(@blocks.size) { |i| i }
        while index = pending.pop?
          queued[index] = false
          block = @blocks[index]
          current = BitArray.new(locals)
          block.successors.each { |other| merge(current, live[other]) }
          block.events.reverse_each { |event| current[event.index] = event.action.read? unless event.action.call? }
          next if current == live[index]
          live[index] = current
          predecessors[index].each do |other|
            next if queued[other]
            queued[other] = true
            pending << other
          end
        end
        live
      end

      private def merge(to : BitArray, from : BitArray) : Nil
        target, source = to.to_slice, from.to_slice
        target.each_index { |i| target[i] |= source[i] }
      end
    end
  end
end
