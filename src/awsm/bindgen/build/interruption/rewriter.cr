module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Makes it possible to interrupt a function during some of its calls: to leave
    # it, and to continue in the middle of the call later.
    #
    # Such calls are numbered from 1. After each one, the function looks at
    # the state: if that says that the call was interrupted, the function saves its
    # variables and the number of the call, and returns to its caller, which does
    # the same.
    #
    # To continue, the function is called again. If the state says so, it
    # restores its variables, and jumps to the call with the number. As WebAssembly
    # can only jump to the end of a block that it is in, whatever comes before a call
    # is put into a block:
    #
    # ```text
    # block                       block
    #   A                           (br_if to the inner end, or br_table to several)
    #   call $f                     A
    #   B                         end
    # end                         call $f
    #                             (leave if the call was interrupted)
    #                             B
    #                           end
    # ```
    #
    # Blocks and loops with calls are jumped to in the same way, and jump on inside.
    # In what the function normally does, it only gets to read the state at its
    # start, after calls, and at the start of some blocks.
    class Rewriter
      private alias Instruction = AST::Instruction
      private alias Expression = AST::Expression
      private alias Op = AST::Opcode
      private alias Type = ::Awsm::Types::ValueType

      # The most places to jump to in one block, as blocks must not be nested too
      # deeply.
      private MAX_LANDINGS = 500

      # A call or block, with its operands before it.
      private record Place, operands : Array(Type), numbers : Range(Int32, Int32), kind : Program::Kind?

      # A block of the new code that can be jumped to the end of.
      private class Label
        getter depth : Int32

        def initialize(@depth : Int32)
        end
      end

      # Where to continue with the calls of the given numbers.
      private record Target, numbers : Range(Int32, Int32), label : Label

      # Code that jumps to where a function was interrupted. That at the start of
      # the function also restores its variables. `falls` is whether the code after it
      # may be the right place, too.
      private record Dispatch, targets : Array(Target), entry : Bool, falls : Bool = false

      @params : Array(Type)
      @results : Array(Type)
      @locals : Array(Type)

      # `calls` has the calls that may be interrupted, by index.
      def initialize(@module : AST::Module, @context : Validation::ModuleContext, @globals : Globals, @program : Program,
                     @function : AST::Function, @flow : Flow, @calls : Set(Int32))
        type = @module.types.func_type(@function.type_idx)
        @params = type.params.types
        @results = type.results.types
        @locals = @params + @function.locals
        @places = {} of UInt64 => Place
        @labels = [] of Label
        @nesting = [] of Label
        # Variables for operands, by type, and how many are in use.
        @temporaries = {} of Type => Array(UInt32)
        @used = Hash(Type, Int32).new(0)
        @saved = [] of UInt32
        # Parts of blocks that have too many places to jump to. They are blocks of
        # their own, which branches do not know about.
        @groups = Set(UInt64).new
      end

      def rewrite : AST::Function
        find_places
        live = @flow.live_after(@calls, @locals.size)
        @locals.each_index { |i| @saved << i.to_u32 if live[i] }
        @call_number = add_local(Type::I32)
        @frame = add_local(Type::I32)

        # The code for restoring variables is in the middle, but not all of them are
        # known before the end.
        @restore = [] of Instruction
        enter_label { |outside| @labels << outside; @body = body }
        restore(@restore)
        AST::Function.new(@function.type_idx, @locals[@params.size..], @body)
      end

      @call_number = 0_u32
      @frame = 0_u32
      @restore = [] of Instruction
      @body = [] of Instruction

      private def body : Expression
        content = enter_label do |leave|
          @leave = leave
          sequence(@function.body, Dispatch.new([] of Target, entry: true))
        end
        content << simple(Op::Return)
        body = [AST::BlockInstruction.new(Op::Block, AST::BlockType.value(Type::I32), content)] of Instruction
        save(body)
        @results.each { |type| body << zero(type) }
        body
      end

      @leave : Label?

      # Yields a new label for the code that the block generates.
      private def enter_label(& : Label -> T) : T forall T
        label = Label.new(@nesting.size)
        @nesting << label
        result = yield label
        @nesting.pop
        result
      end

      private def add_local(type : Type) : UInt32
        @locals << type
        @locals.size.to_u32 - 1
      end

      # Numbers the calls, and finds blocks that have some.
      private def find_places : Nil
        operands = {} of UInt64 => Array(Type)
        validator = Validation::ExpressionValidator.new(@context, @locals, @params.size)
        indices = {} of UInt64 => Int32
        @flow.calls.each_with_index { |call, i| indices[call.object_id] = i if @calls.includes?(i) }
        validator.validate(@function.body, @results) do |instruction|
          if indices.has_key?(instruction.object_id) || instruction.is_a?(AST::BlockInstruction | AST::TryTableInstruction)
            operands[instruction.object_id] = validator.operands
          end
        end
        find_places(@function.body, 1, indices, operands)
      end

      # Returns the next number.
      private def find_places(body : Expression, number : Int32, indices : Hash(UInt64, Int32), operands : Hash(UInt64, Array(Type))) : Int32
        body.each do |instruction|
          first = number
          kind = nil
          case instruction
          when AST::BlockInstruction, AST::TryTableInstruction
            number = find_places(instruction.body, number, indices, operands)
            raise BuildError.new("the program has a block with parameters, which is not supported") if number > first && instruction.block_type.kind.type_index?
          else
            next unless indices.has_key?(instruction.object_id)
            number += 1
            kind = @program.leaf(instruction.func_idx) if instruction.is_a?(AST::CallInstruction)
          end
          @places[instruction.object_id] = Place.new(operands[instruction.object_id], first...number, kind) if number > first
        end
        number
      end

      # What is before a place to jump to: `start` is the position of the first
      # instruction after it, and `operands` are the types of what is on the stack.
      private record Landing, start : Int32, place : Place, operands : Array(Type), selector : UInt32?

      private def landings(body : Expression) : Array(Landing)
        landings = [] of Landing
        first = 0
        body.each_with_index do |instruction, i|
          place = @places[instruction.object_id]?
          if place
            start, selector = place.kind ? {i, nil} : operand_start(body, i, first)
            landings << Landing.new(start, place, place.operands[0, place.operands.size - (i - start)], selector)
            first = i + 1
          end
        end
        landings
      end

      # Operands that are variables or constants can be repeated, so that there is no
      # need to put them elsewhere. Returns where they start, but not before `first`,
      # and the variable that selects the function of an indirect call.
      private def operand_start(body : Expression, call : Int32, first : Int32) : {Int32, UInt32?}
        count = case instruction = body[call]
                when AST::CallInstruction         then @context.function_type(instruction.func_idx).params.size
                when AST::CallIndirectInstruction then @module.types.func_type(instruction.type_idx).params.size + 1
                else                                   return {call, nil}
                end
        start = call
        while start > first && call - start < count && body[start - 1].opcode.in?(Op::LocalGet, Op::I32Const, Op::I64Const, Op::F32Const, Op::F64Const)
          start -= 1
        end
        last = body[call - 1] if start < call && instruction.is_a?(AST::CallIndirectInstruction)
        {start, last.is_a?(AST::VarInstruction) ? last.index : nil}
      end

      # Generates the code for the content of a block.
      private def sequence(body : Expression, dispatch : Dispatch?) : Expression
        landings = landings(body)
        if landings.size > MAX_LANDINGS && (grouped = group(body, landings))
          return sequence(grouped, dispatch)
        end

        # The code before each place is in a block, which has the code before
        # the previous place in it.
        labels = landings.map { Label.new(0) }
        base = @nesting.size
        landings.each_index { |i| @nesting << (labels[i] = Label.new(base + landings.size - 1 - i)) }
        labels.each { |label| @nesting[label.depth] = label }
        output = [] of Instruction

        first = landings.first?
        # A block at the very start is where the code gets to in any case.
        inherits = first && first.start == 0 && (block = body[0]).is_a?(AST::BlockInstruction | AST::TryTableInstruction) && !block.opcode.loop?
        if dispatch
          targets = landings.map_with_index { |landing, i| Target.new(landing.place.numbers, labels[i]) }
          # Without anything before the first place, that is where to go otherwise.
          falls = inherits || first && first.start == 0 && first.place.kind.nil?
          targets.shift if falls
          dispatch = Dispatch.new(dispatch.targets + targets, dispatch.entry, dispatch.falls || !!falls)
          unless inherits
            generate(dispatch, output)
            dispatch = nil
          end
        end

        position = 0
        landings.each_with_index do |landing, i|
          while position < landing.start
            append(output, body[position])
            position += 1
          end
          used = @used.dup
          instruction = body[landing.place.kind ? position : landing_index(body, landing)]
          values = landing.operands.reverse.map { |type| temporary(type) }.reverse!
          values.reverse_each { |local| output << local(Op::LocalSet, local) }
          keep(instruction, landing, values)
          if kind = landing.place.kind
            output << i32(LEAVING) << global(Op::GlobalSet, @globals.state)
            output << i32(landing.place.numbers.begin)
            output << branch(Op::Br, @leave.not_nil!)
          end
          @nesting.pop
          output = [AST::BlockInstruction.new(Op::Block, AST::BlockType.empty, output)] of Instruction unless output.empty?
          values.each { |local| output << local(Op::LocalGet, local) }
          if kind
            output << i32(0) << global(Op::GlobalSet, @globals.state)
            position += 1
          else
            until body[position].same?(instruction)
              append(output, body[position])
              position += 1
            end
            position += 1
            if block?(instruction)
              append_block(output, instruction, i == 0 ? dispatch : nil)
            else
              output << instruction
              check(output, landing.place.numbers.begin)
            end
          end
          @used = used
        end
        while position < body.size
          append(output, body[position])
          position += 1
        end
        output
      end

      private def landing_index(body : Expression, landing : Landing) : Int32
        (landing.start...body.size).find! { |i| @places[body[i].object_id]?.try(&.numbers) == landing.place.numbers }
      end

      private def block?(instruction : Instruction) : Bool
        instruction.is_a?(AST::BlockInstruction | AST::TryTableInstruction)
      end

      # Sees to it that operands which are needed later are saved.
      private def keep(instruction : Instruction, landing : Landing, values : Array(UInt32)) : Nil
        landing.selector.try { |local| save_local(local) }
        needed = values.size
        case instruction
        when AST::CallInstruction
          unless landing.place.kind
            needed -= @context.function_type(instruction.func_idx).params.size - (landing.place.operands.size - values.size)
          end
        when AST::CallIndirectInstruction
          repeated = landing.place.operands.size - values.size
          # The selector is the last operand.
          save_local(values.last) if repeated == 0
          needed -= @module.types.func_type(instruction.type_idx).params.size + 1 - repeated
        end
        values.first(needed).each { |local| save_local(local) }
      end

      private def save_local(local : UInt32) : Nil
        @saved << local unless @saved.includes?(local)
      end

      # A variable that is not in use, for an operand.
      private def temporary(type : Type) : UInt32
        locals = @temporaries[type] ||= [] of UInt32
        index = @used[type]
        @used[type] = index + 1
        locals << add_local(type) if index == locals.size
        locals[index]
      end

      # Divides a block with many places into some with fewer. That is only possible
      # where there are no operands. Returns nil if there is no such place.
      private def group(body : Expression, landings : Array(Landing)) : Expression?
        groups = [] of Instruction
        position = 0
        count = 0
        numbers = landings.first.place.numbers.begin
        landings.each do |landing|
          if count >= MAX_LANDINGS // 2 && landing.operands.empty?
            first = landing.place.numbers.begin
            group = AST::BlockInstruction.new(Op::Block, AST::BlockType.empty, body[position...landing.start])
            @groups << group.object_id
            @places[group.object_id] = Place.new([] of Type, numbers...first, nil)
            groups << group
            position = landing.start
            numbers = first
            count = 0
          end
          count += 1
        end
        groups + body[position..] unless groups.empty?
      end

      # Adds an instruction without anything that can be interrupted.
      private def append(output : Expression, instruction : Instruction) : Nil
        if block?(instruction)
          append_block(output, instruction, nil)
        else
          output << relocate(instruction)
        end
      end

      private def append_block(output : Expression, instruction : Instruction, dispatch : Dispatch?) : Nil
        interruptible = @places.has_key?(instruction.object_id)
        dispatch ||= Dispatch.new([] of Target, entry: false) if interruptible
        case instruction
        when AST::TryTableInstruction
          catches = instruction.catches.map { |clause| AST::CatchClause.new(clause.kind, depth(clause.label_idx), clause.tag_idx) }
          output << AST::TryTableInstruction.new(instruction.block_type, catches, inside(instruction.body, dispatch))
        when AST::BlockInstruction
          output << AST::BlockInstruction.new(instruction.opcode, instruction.block_type, inside(instruction.body, dispatch, @groups.includes?(instruction.object_id)))
        end
      end

      private def inside(body : Expression, dispatch : Dispatch?, hidden : Bool = false) : Expression
        enter_label do |label|
          @labels << label unless hidden
          content = sequence(body, dispatch)
          @labels.pop unless hidden
          content
        end
      end

      # The same instruction, for the new depth of the blocks that it branches to.
      private def relocate(instruction : Instruction) : Instruction
        case instruction
        when AST::BrInstruction
          AST::BrInstruction.new(instruction.opcode, depth(instruction.label_idx))
        when AST::BrTableInstruction
          AST::BrTableInstruction.new(instruction.labels.map { |label| depth(label) }, depth(instruction.default_label))
        else
          instruction
        end
      end

      private def depth(label : UInt32) : UInt32
        depth(@labels[@labels.size - 1 - label])
      end

      private def depth(label : Label) : UInt32
        (@nesting.size - 1 - label.depth).to_u32
      end

      # Leaves the function if the last call was interrupted.
      private def check(output : Expression, number : Int32) : Nil
        output << global(Op::GlobalGet, @globals.state)
        content = enter_label { [i32(number), branch(Op::Br, @leave.not_nil!)] of Instruction }
        output << AST::IfInstruction.new(AST::BlockType.empty, content, [] of Instruction)
      end

      # Jumps to where the function was interrupted, if it was.
      private def generate(dispatch : Dispatch, output : Expression) : Nil
        targets = dispatch.targets
        return if targets.empty? && !dispatch.entry
        if !dispatch.entry && !dispatch.falls && targets.size == 1
          output << global(Op::GlobalGet, @globals.state) << branch(Op::BrIf, targets[0].label)
          return
        end
        content = enter_label do |skip|
          code = [global(Op::GlobalGet, @globals.state), simple(Op::I32Eqz), branch(Op::BrIf, skip)] of Instruction
          if dispatch.entry
            # This is filled in later.
            restoring = AST::BlockInstruction.new(Op::Block, AST::BlockType.empty, @restore)
            code << restoring
          end
          jump(code, targets, skip)
          code
        end
        output << AST::BlockInstruction.new(Op::Block, AST::BlockType.empty, content)
      end

      private def jump(code : Expression, targets : Array(Target), skip : Label) : Nil
        return if targets.empty?
        first = targets.min_of(&.numbers.begin)
        last = targets.max_of(&.numbers.end)
        table = Array.new(last - first, depth(skip))
        targets.each { |target| target.numbers.each { |number| table[number - first] = depth(target.label) } }
        code << global(Op::GlobalGet, @globals.state) << i32(first) << simple(Op::I32Sub)
        code << AST::BrTableInstruction.new(table, depth(skip))
      end

      # The offset of each saved variable after the number of the call, and the size
      # of everything.
      private def layout : {Array({UInt32, Type, Int32}), Int32}
        offset = 4
        entries = @saved.map do |local|
          type = @locals[local]
          size = case type
                 when .i32?, .f32? then 4
                 when .i64?, .f64? then 8
                 when .v128?       then 16
                 else                   raise BuildError.new("a variable of type #{type} is in use during a call that may be interrupted, which is not supported")
                 end
          {local, type, offset}.tap { offset += size }
        end
        {entries, offset}
      end

      # Saves the variables on top of those of the functions that it called. The
      # number of the call is on the stack.
      private def save(output : Expression) : Nil
        entries, size = layout
        output << local(Op::LocalSet, @call_number)
        output << global(Op::GlobalGet, @globals.frames) << local(Op::LocalTee, @frame)
        output << i32(size) << simple(Op::I32Add) << global(Op::GlobalSet, @globals.frames)
        # They must not get to the stack that is in memory.
        output << global(Op::GlobalGet, @globals.frames) << global(Op::GlobalGet, @globals.stack_pointer) << simple(Op::I32GtU)
        output << AST::IfInstruction.new(AST::BlockType.empty, [AST::CallInstruction.new(@globals.overflow)] of Instruction, [] of Instruction)
        output << local(Op::LocalGet, @frame) << local(Op::LocalGet, @call_number) << access(Type::I32, 0, store: true)
        entries.each do |local, type, offset|
          output << local(Op::LocalGet, @frame) << local(Op::LocalGet, local) << access(type, offset, store: true)
        end
      end

      private def restore(output : Expression) : Nil
        entries, size = layout
        output << global(Op::GlobalGet, @globals.frames) << i32(size) << simple(Op::I32Sub)
        output << local(Op::LocalTee, @frame) << global(Op::GlobalSet, @globals.frames)
        entries.each do |local, type, offset|
          output << local(Op::LocalGet, @frame) << access(type, offset, store: false) << local(Op::LocalSet, local)
        end
        output << local(Op::LocalGet, @frame) << access(Type::I32, 0, store: false) << global(Op::GlobalSet, @globals.state)
      end

      private def access(type : Type, offset : Int32, store : Bool) : Instruction
        memarg = AST::MemArg.new(2_u32, offset)
        if type.v128?
          return AST::SimdMemInstruction.new(store ? AST::SimdOpcode::V128Store : AST::SimdOpcode::V128Load, memarg)
        end
        opcode = case type
                 when .i32? then store ? Op::I32Store : Op::I32Load
                 when .i64? then store ? Op::I64Store : Op::I64Load
                 when .f32? then store ? Op::F32Store : Op::F32Load
                 else            store ? Op::F64Store : Op::F64Load
                 end
        AST::MemoryInstruction.new(opcode, memarg)
      end

      private def zero(type : Type) : Instruction
        case type
        when .i32? then i32(0)
        when .i64? then AST::I64ConstInstruction.new(0_i64)
        when .f32? then AST::F32ConstInstruction.new(0_f32)
        when .f64? then AST::F64ConstInstruction.new(0_f64)
        else            raise BuildError.new("a function that may be interrupted returns a #{type}, which is not supported")
        end
      end

      private def simple(opcode : Op) : Instruction
        AST::SimpleInstruction.new(opcode)
      end

      private def i32(value : Int32) : Instruction
        AST::I32ConstInstruction.new(value)
      end

      private def local(opcode : Op, index : UInt32) : Instruction
        AST::VarInstruction.new(opcode, index)
      end

      private def global(opcode : Op, index : UInt32) : Instruction
        AST::VarInstruction.new(opcode, index)
      end

      private def branch(opcode : Op, label : Label) : Instruction
        AST::BrInstruction.new(opcode, depth(label))
      end
    end
  end
end
