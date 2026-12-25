module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Which functions of a module can be interrupted, and during which calls.
    #
    # There are two reasons for that: other fibers run (`Kind::Switch`), or the
    # garbage collector does (`Kind::Collect`). The latter can be put off. That is
    # done where an exception is about to be raised, so that functions that only
    # allocate memory for exceptions are not affected.
    class Program
      private alias Instruction = AST::Instruction

      @[Flags]
      enum Kind
        Switch
        Collect
      end

      # What the runtime tells about its functions, by names of exports.
      private SWITCH       = "__awsm_switch"
      private COLLECT      = "__awsm_collect"
      private BOUNDARY     = "__awsm_boundary"
      private UNSWITCHABLE = "__awsm_unswitchable"
      private BOUNDED      = "__awsm_bounded"

      # A function with its calls of others that can be interrupted.
      private class Function
        getter flow : Flow

        # The index of the block that a call is in.
        getter places : Array(Int32)

        # Never interrupted: it runs what is.
        property? boundary = false

        # Whether other fibers must not run meanwhile.
        property? unswitchable = false

        # Whether it only allocates a little, although its code does not show that.
        property? bounded = false

        def initialize(body : AST::Expression)
          @flow = Flow.new(body)
          @places = Array.new(@flow.calls.size, 0)
          @flow.blocks.each_with_index do |block, i|
            block.events.each { |event| @places[event.index] = i if event.action.call? }
          end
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
      @bounded = {} of UInt32 => Bool

      def initialize(@module : AST::Module)
        @imports = @module.import_func_count
        @types = AST::IndexSpaces.new(@module).functions
        @exports = @module.exports.select(&.kind.function?).to_h { |export| {export.name, export.index} }
        @functions = @module.functions.map { |function| Function.new(function.body) }
        @kinds = Array.new(@types.size, Kind::None)
        find_tables
        find_callers
        mark
        spread(:switch) { true }
        spread(:collect) { true }
        all = @kinds.dup
        @kinds.map! { |kind| kind & Kind::Switch }
        spread(:collect) { |caller, call| !deferred?(caller, call, all) }
        @deferrable = all
      end

      @deferrable = [] of Kind

      def flow(index : UInt32) : Flow
        @functions[index - @imports].flow
      end

      def interruptible?(index : UInt32) : Bool
        !@kinds[index].none?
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
        {BOUNDARY, UNSWITCHABLE, BOUNDED}.any? { |marker| index == @exports[marker]? }
      end

      # The calls in a function that can be interrupted, by their index.
      def interruptible_calls(index : UInt32) : Set(Int32)
        select_calls(index) { |call| interrupted?(index, call) }
      end

      # The calls in a function during which garbage must not be collected.
      def deferring_calls(index : UInt32) : Set(Int32)
        select_calls(index) { |call| deferred?(index, call, @deferrable) }
      end

      private def select_calls(index : UInt32, & : Int32 -> Bool) : Set(Int32)
        calls = Set(Int32).new
        return calls if boundary?(index)
        flow(index).calls.each_index { |call| calls << call if yield call }
        calls
      end

      private def interrupted?(caller : UInt32, call : Int32) : Bool
        kinds = targets(flow(caller).calls[call]).reduce(Kind::None) { |kind, target| kind | @kinds[target] }
        !kinds.none? && !deferred?(caller, call, @deferrable)
      end

      private def boundary?(index : UInt32) : Bool
        @functions[index - @imports].boundary?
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

      private def find_tables : Nil
        @module.elements.each &.init.each &.each do |instruction|
          next unless instruction.is_a?(AST::RefFuncInstruction)
          functions = @tables[canonical(@types[instruction.func_idx])] ||= [] of UInt32
          functions << instruction.func_idx unless functions.includes?(instruction.func_idx)
        end
      end

      private def find_callers : Nil
        @functions.each_with_index do |function, i|
          caller = @imports + i
          function.flow.calls.each_with_index do |instruction, call|
            target = case instruction
                     when AST::CallInstruction         then {:function, instruction.func_idx}
                     when AST::CallIndirectInstruction then {:type, canonical(instruction.type_idx)}
                     end
            (@callers[target] ||= [] of {UInt32, Int32}) << {caller, call} if target
          end
        end
      end

      private def mark : Nil
        {BOUNDARY, UNSWITCHABLE, BOUNDED}.each do |marker|
          index = @exports[marker]? || next
          @callers[{:function, index}]?.try &.each do |caller, _|
            function = @functions[caller - @imports]
            case marker
            when BOUNDARY then function.boundary = true
            when BOUNDED  then function.bounded = true
            else               function.unswitchable = true
            end
          end
        end
      end

      # Marks all functions that lead to one that interrupts, as far as the block
      # returns true for their calls.
      private def spread(kind : Kind, & : UInt32, Int32 -> Bool) : Nil
        leaf = @exports[kind.switch? ? SWITCH : COLLECT]? || return
        pending = [leaf]
        @kinds[leaf] |= kind
        reached = Set(UInt32).new
        while index = pending.pop?
          targets = [{:function, index}]
          type = canonical(@types[index])
          # Calling a type counts once there is one such function.
          targets << {:type, type} if @tables[type]?.try(&.includes?(index)) && reached.add?(type)
          targets.each do |target|
            @callers[target]?.try &.each do |caller, call|
              function = @functions[caller - @imports]
              next if @kinds[caller].includes?(kind) || function.boundary? || kind.switch? && function.unswitchable?
              next unless yield caller, call
              @kinds[caller] |= kind
              pending << caller
            end
          end
        end
      end

      # Whether garbage is not collected during a call: when an exception is raised
      # afterwards in any case, and only little is allocated until then.
      private def deferred?(caller : UInt32, call : Int32, kinds : Array(Kind)) : Bool
        function = @functions[caller - @imports]
        return false unless function.flow.doomed[function.places[call]]
        targets = targets(function.flow.calls[call])
        targets.any? { |target| kinds[target].collect? } && targets.all? { |target| bounded?(target, kinds) }
      end

      # Whether a function calls what may collect garbage only a limited number of
      # times, and never lets other fibers run.
      private def bounded?(index : UInt32, kinds : Array(Kind)) : Bool
        return false if kinds[index].switch?
        return true if !kinds[index].collect? || leaf(index)
        known = @bounded[index]?
        return known unless known.nil?
        # Functions that call themselves are not.
        @bounded[index] = false
        function = @functions[index - @imports]
        return @bounded[index] = true if function.bounded?
        @bounded[index] = function.flow.calls.each_with_index.all? do |instruction, call|
          targets = targets(instruction)
          next true unless targets.any? { |target| kinds[target].collect? }
          !function.flow.repeated[function.places[call]] && targets.all? { |target| bounded?(target, kinds) }
        end
      end
    end
  end
end
