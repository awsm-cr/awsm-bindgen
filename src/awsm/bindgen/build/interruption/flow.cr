require "bit_array"

module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # The control flow of a function: blocks of instructions that run one after the
    # other, and where each may continue.
    class Flow
      # Shorthand for `AST::Instruction`.
      private alias Instruction = AST::Instruction

      # What a block does that matters: a local that is read or written, or a call.
      enum Action
        Read
        Write
        Call
      end

      # A single local read, local write, or call event recorded inside a `Block`.
      record Event, action : Action, index : UInt32

      # :nodoc:
      # A basic block of straight-line events and outgoing control-flow edges.
      class Block
        # Local accesses and calls occurring in order within this block.
        getter events = [] of Event

        # Indices of blocks that control may transfer to after this block.
        getter successors = [] of Int32

        # Whether nothing comes after the block, because it traps or throws.
        property? stops = false

        # The number of the innermost loop with the block in its code.
        getter loop : Int32?

        # Creates a basic block belonging to the innermost enclosing *loop* (or `nil`).
        def initialize(@loop : Int32?)
        end
      end

      # A loop, the block at its start, the one after its code, which has all blocks
      # between them, and the number of the loop around it, which is lower.
      record Loop, instruction : Instruction, start : Int32, finish : Int32, outer : Int32? do
        # Returns `true` if *block* lies within this loop's block index range.
        def includes?(block : Int32) : Bool
          start <= block < finish
        end
      end

      # The first block is where the function starts.
      getter blocks = [] of Block

      # Calls in the order in which they are in the code. Events have their indices.
      getter calls = [] of Instruction

      # Blocks where exceptions are caught.
      getter catches = Set(Int32).new

      # All loops discovered in the function, in outer-before-inner order.
      getter loops = [] of Loop

      # The loops whose code is left at its end.
      @ends = Set(Int32).new

      # The number of the loop whose code is visited.
      @loop : Int32?

      @current : Block?

      # Where branches go, from the outermost block, and where exceptions go.
      @labels = [] of Int32
      @handlers = [] of Array(Int32)

      # Builds the control-flow graph for *body* with *locals* total local variables.
      def initialize(body : AST::Expression, @locals : Int32)
        2.times { add }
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

      # Records events and control-flow edges for a single *instruction*.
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
          @catches.concat(@handlers.last)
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

      # Handles control-flow-terminating simple instructions (`return`, `throw_ref`,
      # and `unreachable`).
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

      # Visits a `loop` *instruction*, recording its header, body, and exit range.
      private def visit_loop(instruction : AST::BlockInstruction) : Nil
        outer = @loop
        @loop = number = @loops.size
        header = add
        @loops << Loop.new(instruction, header, header, outer)
        start(header)
        @labels << header
        visit(instruction.body)
        @labels.pop
        @loop = outer
        @loops[number] = @loops[number].copy_with(finish: @blocks.size)
        return unless @current
        start(add)
        @ends << number
      end

      # Visits a structured `block` or `try_table` *body* and starts its exit block.
      private def visit_block(body : AST::Expression) : Nil
        exit = add
        @labels << exit
        visit(body)
        @labels.pop
        # Even if the end is not reached, branches may lead there. If none do, nothing
        # is known to be alive there.
        start(exit)
      end

      # Appends a new `Block` to `#blocks` and returns its index.
      private def add : Int32
        @blocks << Block.new(@loop)
        @blocks.size - 1
      end

      # Resolves a relative branch label *index* to its target block index.
      private def label(index : UInt32) : Int32
        @labels[@labels.size - 1 - index]
      end

      # Appends an `Event` with *action* and *index* to the current block.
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

      # Adds control-flow edges from the current block to every active exception handler.
      private def raise_to_handlers : Nil
        @handlers.each &.each { |handler| continue(handler) }
      end

      # Clears the current block after an unconditional transfer of control.
      private def leave : Nil
        @current = nil
      end

      # Marks the current block as terminating via trap or throw and clears it.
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

      # For each block index, the list of predecessor block indices that have edges to it.
      getter predecessors : Array(Array(Int32)) do
        predecessors = Array.new(@blocks.size) { [] of Int32 }
        @blocks.each_with_index { |block, i| block.successors.each { |other| predecessors[other] << i } }
        predecessors
      end

      # The innermost loop that a block is part of: one that may continue from there
      # with another round. Whatever is done again and again in a call of a function is
      # part of a loop, and each round goes through its start.
      def loop_of(block : Int32) : Loop?
        number = @blocks[block].loop
        while number
          candidate = @loops[number]
          return candidate if members(number).includes?(block)
          number = candidate.outer
        end
      end

      # Whether the end of the code of a loop is reached.
      def ends?(number : Int32) : Bool
        @ends.includes?(number)
      end

      # The blocks outside of the code of a loop that it may continue with.
      def after(number : Int32) : Set(Int32)
        current = @loops[number]
        after = Set(Int32).new
        (current.start...current.finish).each do |i|
          @blocks[i].successors.each { |other| after << other unless current.includes?(other) }
        end
        after
      end

      @members = {} of Int32 => Set(Int32)

      # The blocks from which the start of a loop is reached without leaving its code.
      private def members(number : Int32) : Set(Int32)
        @members[number] ||= begin
          current = @loops[number]
          members = Set(Int32).new
          pending = [current.start]
          while index = pending.pop?
            predecessors[index].each do |other|
              pending << other if current.includes?(other) && members.add?(other) && other != current.start
            end
          end
          members
        end
      end

      # The locals whose values are needed after each of the given calls, in order.
      def live_after(calls : Set(Int32)) : Hash(Int32, Array(UInt32))
        result = {} of Int32 => Array(UInt32)
        @blocks.each do |block|
          next unless block.events.any? { |event| event.action.call? && calls.includes?(event.index.to_i) }
          current = Set(UInt32).new
          block.successors.each { |other| current.concat(live[other]) }
          block.events.reverse_each do |event|
            case event.action
            in .read?  then current << event.index
            in .write? then current.delete(event.index)
            in .call?  then result[event.index.to_i] = current.to_a.sort! if calls.includes?(event.index.to_i)
            end
          end
        end
        result
      end

      # Returns `true` if *local* is live at the start of *block*.
      def live?(local : UInt32, block : Int32) : Bool
        live[block].bsearch { |other| other >= local } == local
      end

      # The locals whose values are needed at the start of each block, in order. Each one
      # is followed from where it is read back to where it is written, as most are
      # needed in few blocks, but there can be many thousands of both.
      private getter live : Array(Array(UInt32)) do
        reads = Array.new(@locals) { [] of Int32 }
        writes = Array.new(@locals) { [] of Int32 }
        @blocks.each_with_index do |block, i|
          block.events.each do |event|
            next if event.action.call? || writes[event.index].last? == i
            blocks = event.action.read? ? reads[event.index] : writes[event.index]
            blocks << i unless blocks.last? == i
          end
        end
        live = @blocks.map { [] of UInt32 }
        written = Array(UInt32?).new(@blocks.size, nil)
        @locals.times do |i|
          local = i.to_u32
          writes[i].each { |block| written[block] = local }
          pending = reads[i]
          while block = pending.pop?
            next if live[block].last? == local
            live[block] << local
            predecessors[block].each { |other| pending << other unless written[other] == local }
          end
        end
        live
      end
    end
  end
end
