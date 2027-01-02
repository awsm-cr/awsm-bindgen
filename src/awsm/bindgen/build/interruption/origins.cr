module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Finds variables of a function that may have an address outside of the object that it
    # was calculated from.
    #
    # The garbage collector keeps an object if there is an address of any of its bytes.
    # But if a program uses `pointer[i - 1]`, the optimizer may calculate `pointer - size`
    # once, and not need `pointer` afterwards. A loop that goes backwards may only have
    # the address after an object.
    #
    # So if something negative was added to a variable, and it may be used as an
    # address, there is a distance to where the object may be. If something else was added,
    # or if the variable is where to go back from, the object may end right before it.
    # Nothing like that is known about others, and looking there in any case would keep
    # the neighbors of everything that is in use. This is a guess: if it was no address,
    # looking there does no harm.
    class Origins
      # Shorthand for `AST::Opcode`.
      private alias Op = AST::Opcode

      # The distance from the address after an object.
      private END = Set{-1}

      # Larger distances are not from an index that is a bit off.
      private MAX_DISTANCE = 65536

      # What is known about an operand: the distances, the variables whose distances
      # are right for it, too, and its value if that is constant.
      private record Value, distances = Set(Int32).new, locals = Set(UInt32).new, constant : Int32? = nil do
        # Merges the candidate distances and source locals of `self` and *other*.
        def +(other : Value) : Value
          Value.new(distances | other.distances, locals | other.locals)
        end
      end

      # What was assigned to each variable.
      @locals = {} of UInt32 => Value

      # Variables that may be used as addresses.
      @addresses = Set(UInt32).new

      # Variables that something is subtracted from.
      @ends = Set(UInt32).new

      # What is on the stack before some instructions.
      @operands = {} of UInt64 => Array(Value)

      @position = 0

      # `heights` has the number of operands in the current block before each
      # instruction. `#operands` works for the instructions in `places`.
      def initialize(@context : Validation::ModuleContext, @types : ::Awsm::Types::TypeSection, body : AST::Expression,
                     @heights : Array(Int32), @places : Set(UInt64))
        visit(body)
        raise BuildError.new("BUG: instructions were not visited") unless @position == @heights.size
        @ends.each { |local| @locals[local] = (@locals[local]? || Value.new) + Value.new(END) }
        find_addresses
        spread_distances
      end

      # The distances for a variable.
      def distances(local : UInt32) : Set(Int32)
        value = @locals[local]? if @addresses.includes?(local)
        value ? value.distances : Set(Int32).new
      end

      # The distances for the operands before an instruction.
      def operands(instruction : AST::Instruction) : Array(Set(Int32))
        @operands[instruction.object_id].map do |value|
          value.locals.reduce(value.distances) { |distances, local| distances | distances(local) }
        end
      end

      # Abstractly interprets *body* to track operand origins and record stack
      # snapshots at each instruction in `@places`.
      private def visit(body : AST::Expression) : Nil
        stack = [] of Value
        body.each do |instruction|
          resize(stack, @heights[@position])
          @position += 1
          @operands[instruction.object_id] = stack.dup if @places.includes?(instruction.object_id)
          case instruction
          when AST::VarInstruction
            visit(instruction, stack)
          when AST::I32ConstInstruction
            stack << Value.new(constant: instruction.value)
          when AST::BlockInstruction, AST::TryTableInstruction
            visit(instruction.body)
          when AST::IfInstruction
            visit(instruction.then_body)
            visit(instruction.else_body)
          when AST::CallInstruction
            call(@context.function_type(instruction.func_idx), 0, stack)
          when AST::CallIndirectInstruction
            call(@types.func_type(instruction.type_idx), 1, stack)
          when AST::SimpleInstruction
            visit(instruction.opcode, stack)
          when AST::MemoryInstruction
            access(instruction.opcode, stack)
          else
            # Whatever this does with addresses, they are operands.
            stack.each { |value| @addresses.concat(value.locals) }
          end
        end
      end

      # Operands that nothing is known about are added where they are missing. This also
      # removes those that an instruction has used.
      private def resize(stack : Array(Value), height : Int32) : Nil
        stack.pop(stack.size - height) if stack.size > height
        (height - stack.size).times { stack << Value.new }
      end

      # Updates *stack* and `@locals` for a local-variable *instruction*.
      private def visit(instruction : AST::VarInstruction, stack : Array(Value)) : Nil
        case instruction.opcode
        when .local_get?
          stack << Value.new(locals: Set{instruction.index})
        when .local_set?, .local_tee?
          value = stack.pop? || return
          @locals[instruction.index] = (@locals[instruction.index]? || Value.new) + value
          stack << Value.new(locals: Set{instruction.index})
        end
      end

      # Updates *stack* and `@ends` for arithmetic and `select` *opcode*s that may
      # derive offset pointers from object addresses.
      private def visit(opcode : Op, stack : Array(Value)) : Nil
        case opcode
        when .i32_add?
          right, left = pop(stack), pop(stack)
          left, right = right, left if left.constant
          distance = right.constant.try { |constant| 0 &- constant }
          if distance && 0 < distance <= MAX_DISTANCE
            @ends.concat(left.locals)
            stack << left + Value.new(Set{distance})
          else
            stack << left + right + Value.new(END)
          end
        when .select?
          pop(stack)
          stack << pop(stack) + pop(stack)
        when .i32_sub?
          pop(stack)
          @ends.concat(pop(stack).locals)
          stack << Value.new
        when .i32_shl?, .i32_mul?, .i32_and?
          # An address is not what these are for.
          2.times { pop(stack) }
          stack << Value.new
        end
      end

      # Records base-pointer locals used by a memory load or store *opcode* on *stack*.
      private def access(opcode : Op, stack : Array(Value)) : Nil
        value = pop(stack)
        stores = opcode.to_s.includes?("Store")
        value = pop(stack) if stores
        @addresses.concat(value.locals)
        stack << Value.new unless stores
      end

      # Pops and returns the top `Value` from *stack*, or an empty `Value` if empty.
      private def pop(stack : Array(Value)) : Value
        stack.pop? || Value.new
      end

      # Marks argument locals passed to a call of signature *type* (plus *more*
      # extra operands such as an indirect call selector) as potential addresses.
      private def call(type : ::Awsm::Types::FuncType, more : Int32, stack : Array(Value)) : Nil
        (type.params.size + more).times { @addresses.concat(pop(stack).locals) }
        type.results.size.times { stack << Value.new }
      end

      # Adds the variables that addresses are calculated from.
      private def find_addresses : Nil
        pending = @addresses.to_a
        while local = pending.pop?
          @locals[local]?.try &.locals.each { |other| pending << other if @addresses.add?(other) }
        end
      end

      # Adds the distances of other variables to those that got their values.
      private def spread_distances : Nil
        users = {} of UInt32 => Array(UInt32)
        @locals.each { |local, value| value.locals.each { |other| (users[other] ||= [] of UInt32) << local } }
        pending = @locals.keys
        while other = pending.pop?
          distances = @locals[other].distances
          users[other]?.try &.each do |local|
            known = @locals[local].distances
            size = known.size
            known.concat(distances)
            pending << local if known.size > size
          end
        end
      end
    end
  end
end
