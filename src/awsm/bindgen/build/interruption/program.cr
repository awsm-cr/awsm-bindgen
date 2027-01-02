module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Which functions of a module can be interrupted, and during which calls.
    #
    # There are two reasons for that: other fibers run (`Kind::Switch`), or the
    # garbage collector does (`Kind::Collect`).
    #
    # Allocating memory is not a reason. Garbage is only collected at safepoints, which
    # are added here, so that most functions that allocate can stay as they are.
    # They are where a program has to come by if it goes on allocating: in
    # each round of a loop that allocates, and at the start of functions that
    # do so and may be called by themselves, or by the runtime. Anything else
    # allocates only a limited number of objects until the next safepoint.
    #
    # What is allocated before an exception is raised counts where that is caught, as
    # it cannot go on without that. Otherwise, everything that may raise would allocate.
    #
    # Work that leads to an exception in any case, like putting its message together, is not
    # a reason either: garbage has to wait during that (see `Holds`).
    #
    # Initializers of constants and class variables run once, but functions that use
    # these do not know when. So their calls of `__awsm_once` do not make them
    # interruptible. If nothing else does, they call `__awsm_once_uninterrupted`.
    class Program
      # Shorthand for `AST::Instruction`.
      private alias Instruction = AST::Instruction

      # Reasons why a function or call site may be interrupted.
      @[Flags]
      enum Kind
        Switch
        Collect
      end

      # Export name of the fiber-switching runtime leaf function.
      private SWITCH = "__awsm_switch"

      # Export name of the garbage-collection runtime leaf function.
      private COLLECT = "__awsm_collect"

      # Export name of the safepoint polling runtime function.
      private SAFEPOINT = "__awsm_safepoint"

      # Export name of the marker indicating an interruption boundary caller.
      private BOUNDARY = "__awsm_boundary"

      # Export name of the marker indicating a non-interruptible boundary caller.
      private QUIET = "__awsm_quiet"

      # Export name of the one-time initializer helper for interruptible callers.
      private ONCE = "__awsm_once"

      # Export name of the one-time initializer helper for non-interruptible callers.
      private QUIETLY = "__awsm_once_uninterrupted"

      # Export name of the marker indicating a function allocates heap objects.
      private ALLOCATES = "__awsm_allocates"

      # A function with its calls of others that can be interrupted.
      private class Function
        # Current instruction body of the function.
        getter body : AST::Expression

        # Control-flow graph computed for `#body`.
        getter flow : Flow

        # The index of the block that a call is in.
        getter places : Array(Int32)

        # Variables that were added to those that it had.
        property added = [] of ::Awsm::Types::ValueType

        # Whether the function is an interruption boundary (calls `__awsm_boundary`).
        property? boundary = false

        # Whether the boundary suppresses interruption (calls `__awsm_quiet`).
        property? quiet = false

        # Whether the function allocates heap memory (calls `__awsm_allocates`).
        property? allocates = false

        # Creates analysis state for a function with *body* and *locals* total locals.
        def initialize(@body : AST::Expression, @locals : Int32)
          @flow = Flow.new(body, @locals)
          @places = Array.new(@flow.calls.size, 0)
          @flow.blocks.each_with_index do |block, i|
            block.events.each { |event| @places[event.index] = i if event.action.call? }
          end
        end

        # The same function with other code, and more variables.
        def with(body : AST::Expression, added = [] of ::Awsm::Types::ValueType) : Function
          function = Function.new(body, @locals + added.size)
          function.boundary = boundary?
          function.quiet = quiet?
          function.allocates = allocates?
          function.added = @added + added
          function
        end

        # Total number of local variables (parameters plus locals) in the function.
        getter locals

        # The number of the call that is only made on the way to an exception.
        def doomed?(call : Int32) : Bool
          @flow.doomed[@places[call]]
        end
      end

      @imports : UInt32
      @functions : Array(Function)
      @types : Array(UInt32)

      # Functions that can be called indirectly, by type.
      @tables = {} of UInt32 => Array(UInt32)

      # Who calls a function or type, by index.
      @callers = {} of {Symbol, UInt32} => Array({UInt32, Int32})

      @exports : Hash(String, UInt32)

      # Why each function may be interrupted.
      @kinds : Array(Kind)

      # Calls during which no garbage is collected.
      @held = Set(UInt64).new

      # `due` is the global variable that is not 0 when safepoints have something to do, and
      # `held` the one that is not 0 while garbage must not be collected, if there is one.
      def initialize(@module : AST::Module, @due : UInt32, @hold : UInt32? = nil)
        @imports = @module.import_func_count
        @types = AST::IndexSpaces.new(@module).functions
        @exports = @module.exports.select(&.kind.function?).to_h { |export| {export.name, export.index} }
        @functions = @module.functions.map { |function| Function.new(function.body, @module.types.func_type(function.type_idx).params.size + function.locals.size) }
        @kinds = Array.new(@types.size, Kind::None)
        find_tables
        find_callers
        mark
        collecting = add_safepoints(@exports[SAFEPOINT]?)
        @exports[COLLECT]?.try { |leaf| collecting << leaf }
        spread(:switch, [@exports[SWITCH]?].compact)
        spread(:collect, collecting)
        @hold.try { |hold| hold(hold) }
      end

      # The variables that were added to a function.
      def added(index : UInt32) : Array(::Awsm::Types::ValueType)
        @functions[index - @imports].added
      end

      # Returns the transformed instruction body of the function at *index*.
      def body(index : UInt32) : AST::Expression
        @functions[index - @imports].body
      end

      # Returns the control-flow graph of the function at *index*.
      def flow(index : UInt32) : Flow
        @functions[index - @imports].flow
      end

      # What one of the functions that interrupt does.
      def leaf(index : UInt32) : Kind?
        case index
        when @exports[SWITCH]?  then Kind::Switch
        when @exports[COLLECT]? then Kind::Collect
        end
      end

      # Whether calls of a function only say something about the caller.
      def marker?(index : UInt32) : Bool
        {BOUNDARY, QUIET, ALLOCATES}.any? { |marker| index == @exports[marker]? }
      end

      # The calls in a function that can be interrupted, by their index.
      def interruptible_calls(index : UInt32) : Set(Int32)
        calls = Set(Int32).new
        return calls if @kinds[index].none?
        flow(index).calls.each_with_index { |call, i| calls << i if !@held.includes?(call.object_id) && targets(call).any? { |target| !@kinds[target].none? } }
        calls
      end

      # The function that a function has to call instead of another one.
      def replacement(caller : UInt32, callee : UInt32) : UInt32
        callee == @exports[ONCE]? && @kinds[caller].none? && caller != @exports[QUIETLY] ? @exports[QUIETLY] : callee
      end

      # What a safepoint does unless there is a reason to call the function at its end.
      GATE = 3

      # Whether a block with the given content is a safepoint.
      def safepoint?(content : AST::Expression) : Bool
        content.size == GATE + 1 && (call = content.last).is_a?(AST::CallInstruction) && call.func_idx == @exports[SAFEPOINT]?
      end

      # The functions that a call may call.
      private def targets(call : Instruction) : Array(UInt32)
        case call
        when AST::CallInstruction         then [call.func_idx]
        when AST::CallIndirectInstruction then @tables[canonical(call.type_idx)]? || [] of UInt32
        else                                   [] of UInt32
        end
      end

      # Types may be in a module more than once.
      private def canonical(type : UInt32) : UInt32
        @module.types.index_of(@module.types.func_type(type)) || type
      end

      # Collects all table-referenced functions grouped by their canonical type index.
      private def find_tables : Nil
        @module.elements.each &.init.each &.each do |instruction|
          next unless instruction.is_a?(AST::RefFuncInstruction)
          functions = @tables[canonical(@types[instruction.func_idx])] ||= [] of UInt32
          functions << instruction.func_idx unless functions.includes?(instruction.func_idx)
        end
      end

      # Builds the reverse call graph mapping each callee function or indirect call
      # type to its `{caller_func_idx, call_number}` call sites.
      private def find_callers : Nil
        @functions.each_with_index do |function, i|
          function.flow.calls.each_with_index do |instruction, call|
            target = case instruction
                     when AST::CallInstruction         then {:function, instruction.func_idx}
                     when AST::CallIndirectInstruction then {:type, canonical(instruction.type_idx)}
                     end
            (@callers[target] ||= [] of {UInt32, Int32}) << {@imports + i, call} if target
          end
        end
      end

      # Flags functions that call the `QUIET`, `BOUNDARY`, or `ALLOCATES` markers.
      private def mark : Nil
        # What a boundary calls may be started again and again, unless it is quiet.
        each_caller(QUIET) { |function| function.boundary = function.quiet = true }
        each_caller(BOUNDARY) { |function| function.boundary = true; function.quiet = false }
        each_caller(ALLOCATES, &.allocates=(true))
      end

      # Yields each defined `Function` that directly calls the exported *marker*.
      private def each_caller(marker : String, & : Function ->) : Nil
        index = @exports[marker]? || return
        @callers[{:function, index}]?.try &.each { |caller, _| yield @functions[caller - @imports] }
      end

      # Adds safepoints that call the given function. Returns the functions with some.
      private def add_safepoints(safepoint : UInt32?) : Array(UInt32)
        changed = [] of UInt32
        return changed unless safepoint
        allocating = find_allocating
        starts = Cycles.find(edges(allocating)) | started_by_runtime
        @functions.each_with_index do |function, i|
          index = @imports + i
          next if !allocating.includes?(index) || function.boundary? || function.allocates?
          loops = Set(UInt64).new
          each_allocation(function, allocating) do |block|
            function.flow.loop_of(block).try { |found| loops << found.instruction.object_id }
          end
          next if loops.empty? && !starts.includes?(index)
          body = in_loops(function.body, loops, safepoint)
          body = [safepoint(safepoint)] + body if starts.includes?(index)
          @functions[i] = function.with(body)
          changed << index
        end
        changed
      end

      # Yields the blocks of a function in which something is allocated, or in which
      # an exception ends up.
      private def each_allocation(function : Function, allocating : Set(UInt32), & : Int32 ->) : Nil
        doomed = function.flow.doomed
        function.flow.calls.each_with_index do |call, number|
          block = function.places[number]
          yield block if !doomed[block] && targets(call).any? { |target| allocating.includes?(target) }
        end
        function.flow.catches.each { |block| yield block unless doomed[block] }
      end

      # Functions that allocate memory for objects, or call one that does.
      private def find_allocating : Set(UInt32)
        allocating = Set(UInt32).new
        @functions.each_with_index do |function, i|
          catches = !function.boundary? && function.flow.catches.any? { |block| !function.flow.doomed[block] }
          allocating << @imports + i if function.allocates? || catches
        end
        # Initializers allocate only once.
        @exports[ONCE]?.try { |index| allocating.delete(index) }
        each_leading_to(allocating.to_a) do |caller, function, call|
          next if function.boundary? || caller == @exports[ONCE]? || function.doomed?(call)
          allocating.add?(caller)
        end
        allocating
      end

      # What allocating functions call to allocate.
      private def edges(allocating : Set(UInt32)) : Array(Array(UInt32))
        Array.new(@types.size) do |index|
          next [] of UInt32 if index < @imports || !allocating.includes?(index.to_u32)
          function = @functions[index - @imports]
          next [] of UInt32 if function.allocates?
          found = Set(UInt32).new
          function.flow.calls.each_with_index do |call, number|
            next if function.doomed?(number)
            targets(call).each { |target| found << target if allocating.includes?(target) }
          end
          found.to_a
        end
      end

      # The host can start these again and again.
      private def started_by_runtime : Set(UInt32)
        started = Set(UInt32).new
        @functions.each do |function|
          next if !function.boundary? || function.quiet?
          function.flow.calls.each_with_index do |call, number|
            started.concat(targets(call)) unless function.doomed?(number)
          end
        end
        started
      end

      # Inserts a safepoint block calling *safepoint* at the start of every loop in
      # *body* whose object ID appears in *loops*.
      private def in_loops(body : AST::Expression, loops : Set(UInt64), safepoint : UInt32) : AST::Expression
        return body if loops.empty?
        body.map do |instruction|
          case instruction
          when AST::BlockInstruction
            content = in_loops(instruction.body, loops, safepoint)
            content = [safepoint(safepoint)] + content if loops.includes?(instruction.object_id)
            AST::BlockInstruction.new(instruction.opcode, instruction.block_type, content)
          when AST::TryTableInstruction
            AST::TryTableInstruction.new(instruction.block_type, instruction.catches, in_loops(instruction.body, loops, safepoint))
          else
            instruction
          end.as(Instruction)
        end
      end

      # Builds a gated safepoint block that skips calling *function* when `@due` is 0.
      private def safepoint(function : UInt32) : Instruction
        content = [
          AST::VarInstruction.new(AST::Opcode::GlobalGet, @due), AST::SimpleInstruction.new(AST::Opcode::I32Eqz),
          AST::BrInstruction.new(AST::Opcode::BrIf, 0_u32), AST::CallInstruction.new(function),
        ] of Instruction
        AST::BlockInstruction.new(AST::Opcode::Block, AST::BlockType.empty, content)
      end

      # Marks the given functions and all that lead to one of them.
      private def spread(kind : Kind, functions : Array(UInt32)) : Nil
        functions.each { |index| @kinds[index] |= kind }
        each_leading_to(functions) do |caller, function, call|
          next if @kinds[caller].includes?(kind) || function.boundary? || kind.collect? && holds?(function, call)
          # Memory is allocated anywhere, also where nothing is prepared.
          raise BuildError.new("BUG: allocating memory can be interrupted") if function.allocates?
          @kinds[caller] |= kind
        end
      end

      # Whether garbage has to wait during a call.
      private def holds?(function : Function, call : Int32) : Bool
        return false unless @hold && function.doomed?(call)
        targets(function.flow.calls[call]).none? { |target| @kinds[target].switch? }
      end

      # Lets garbage wait during calls that do not make the caller interruptible.
      private def hold(global : UInt32) : Nil
        @functions.map! do |function|
          next function if function.boundary?
          calls = Set(UInt64).new
          function.flow.calls.each_with_index do |call, i|
            calls << call.object_id if targets(call).any? { |target| @kinds[target].collect? } && holds?(function, i)
          end
          rescues = function.flow.catches.any? { |block| !function.flow.doomed[block] }
          next function unless rescues || !calls.empty?
          holds = Holds.new(global, function.locals)
          body = holds.hold(function.body, calls)
          body = holds.restore(body, starts_with_safepoint?(body) ? 1 : 0) if rescues
          @held.concat(calls)
          function.with(body, holds.locals)
        end
      end

      # Returns `true` if the first instruction of *body* is an inserted safepoint block.
      private def starts_with_safepoint?(body : AST::Expression) : Bool
        first = body.first?
        first.is_a?(AST::BlockInstruction) && safepoint?(first.body)
      end

      # Yields the callers of functions, and continues with those for which the block
      # does not return a falsey value.
      private def each_leading_to(functions : Array(UInt32), & : UInt32, Function, Int32 -> _) : Nil
        pending = functions.dup
        reached = Set(UInt32).new
        while index = pending.pop?
          # Whoever calls this is not affected.
          next if index == @exports[ONCE]?
          targets = [{:function, index}]
          type = canonical(@types[index])
          # Calling a type counts once there is one such function.
          targets << {:type, type} if @tables[type]?.try(&.includes?(index)) && reached.add?(type)
          targets.each do |target|
            @callers[target]?.try &.each { |caller, call| pending << caller if yield caller, @functions[caller - @imports], call }
          end
        end
      end
    end
  end
end
