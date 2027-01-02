module Awsm::Bindgen
  # :nodoc:
  # Lets procs stand in for others that return something else.
  #
  # Crystal accepts any proc where one is expected that returns nothing, and one that
  # never returns everywhere. It passes on the same function, and other systems do not
  # notice what a caller expects. But WebAssembly checks the type of a function in each
  # indirect call.
  #
  # So each such function gets a twin that returns what the caller expects:
  #
  # ```text
  # define internal void @awsm.twin.0.0(i32 %0) {
  #   %result = call ptr @"~procProc(Int32, String)@program.cr:1"(i32 %0)
  #   ret void
  # }
  # ```
  #
  # Calls that may get one of them ask `@__awsm_proc.0` for the function to call. After
  # linking, `.link` adds a copy of the table of functions that has the twins instead, so
  # that this only adds the size of the table to the number of the function.
  class Procs
    # Prefix for router functions generated for `.link`. Numbers follow.
    ROUTER = "__awsm_proc."

    # Prefix for constant pointer tables pairing original procs with their twins.
    TWINS = "__awsm_twins."

    # Matches an LLVM IR identifier (quoted or bare).
    private NAME = /(?:"[^"]*"|[\w.$-]+)/

    # Matches an LLVM IR function definition or declaration header.
    private START = /\A(?:define|declare) (?:(?:internal|private|dso_local|noundef|signext|zeroext) )*(.+?) @(#{NAME})\(/

    # Matches an instruction storing a function pointer (taking a function's address).
    private TAKEN = /\A\s+store ptr @(#{NAME}), /

    # Matches an indirect `call` or `invoke` through a register operand.
    private CALL = /\A(\s+(?:%#{NAME} = )?(?:tail )?(?:call|invoke) )(%"[^"]*"|%[\w.]+|[a-z]\w*|[{\[<][^@]*[}\]>]) (%#{NAME})\(/

    # Metadata for an LLVM function whose address may be passed as a proc.
    private record Function, name : String, result : String, parameters : Array(String), returns : Bool

    @functions = {} of Array(String) => Array(Function)

    # Functions that need twins, for each type that callers expect.
    @twins = {} of String => Array(Function)
    @count = 0

    # Scans the LLVM IR in *ir* and records functions whose addresses are taken
    # or that represent Crystal procs, grouped by parameter signature.
    def add_functions(ir : IO) : Nil
      taken = Set(String).new
      functions = [] of Function
      ir.each_line do |line|
        if line.starts_with?(' ')
          taken << $1 if line.includes?(" store ptr @") && line.match(TAKEN)
        elsif line.starts_with?("define ") || line.starts_with?("declare ")
          next unless match = line.match(START)
          functions << Function.new(match[2], normalize(match[1]), types(line, match.end), !match[2].includes?("NoReturn)@"))
        end
      end
      functions.each do |function|
        next unless function.name.starts_with?(%("~proc)) || function.name.in?(taken)
        (@functions[function.parameters] ||= [] of Function) << function unless function.parameters.includes?("...")
      end
    end

    # Returns the instructions to use instead of one.
    def rewrite(line : String) : String
      return line unless (line.includes?("call ") || line.includes?("invoke ")) && (match = line.match(CALL))
      result = normalize(match[2])
      others = @functions[types(line, match.end)]?.try &.select { |function| result == "void" ? function.result != "void" : !function.returns }
      return line if others.nil? || others.empty?
      twins = @twins[result] ||= [] of Function
      others.each { |function| twins << function unless twins.includes?(function) }
      name = "%awsm.proc.#{@count += 1}"
      "  #{name} = call ptr @#{ROUTER}#{@twins.keys.index!(result)}(ptr #{match[3]})\n#{match[1]}#{match[2]} #{name}(#{line[match.end..]}"
    end

    # Writes the twins, and returns the names of what the linker has to export.
    def write(output : IO) : Array(String)
      names = [] of String
      @twins.each_with_index do |(result, functions), number|
        functions.each_with_index { |function, i| write_twin(output, "@awsm.twin.#{number}.#{i}", function, result) }
        pairs = functions.map_with_index { |function, i| "ptr @#{function.name}, ptr @awsm.twin.#{number}.#{i}, " }
        # The compiler must not find out that this returns its argument.
        output.puts <<-IR
          @#{TWINS}#{number} = constant [#{functions.size * 2 + 1} x ptr] [#{pairs.join}ptr null]
          define ptr @#{ROUTER}#{number}(ptr %proc) noinline nounwind willreturn memory(none) {
            %function = call ptr asm "# #{number}", "=r,0"(ptr %proc)
            ret ptr %function
          }
          IR
        names << "#{TWINS}#{number}" << "#{ROUTER}#{number}"
      end
      names
    end

    # Emits a wrapper function named *name* into *output* that forwards all
    # arguments to *function* and returns *result* (or traps if *function* is
    # `NoReturn`).
    private def write_twin(output : IO, name : String, function : Function, result : String) : Nil
      parameters = function.parameters.map_with_index { |type, i| "#{type} %#{i}" }.join(", ")
      output.puts "define internal #{result} #{name}(#{parameters}) {"
      output.puts "  #{"%result = " unless function.result == "void"}call #{function.result} @#{function.name}(#{parameters})"
      output.puts function.returns ? "  ret void\n}" : "  unreachable\n}"
    end

    # Crystal uses an empty type for nil.
    private def normalize(type : String) : String
      type == "%Nil" ? "void" : type
    end

    # The types in a list of parameters or arguments that starts at a position.
    private def types(line : String, start : Int32) : Array(String)
      types = [] of String
      depth = 0
      quoted = false
      type = String::Builder.new
      ended = false
      line[start..].each_char do |char|
        quoted = !quoted if char == '"'
        unless quoted
          case char
          when '(', '[', '{', '<' then depth += 1
          when ')', ']', '}', '>'
            break if depth == 0
            depth -= 1
          when ' '
            if depth == 0
              ended = !type.empty?
              next
            end
          when ','
            if depth == 0
              types << type.to_s
              type = String::Builder.new
              ended = false
              next
            end
          end
        end
        type << char unless ended
      end
      types << type.to_s unless type.empty?
      types
    end

    # Shorthand for `AST::Instruction`.
    private alias Instruction = AST::Instruction

    # Shorthand for `AST::Opcode`.
    private alias Op = AST::Opcode

    # Adds the copies of the table to a linked module.
    def self.link(module mod : AST::Module) : Nil
      routers = mod.exports.compact_map { |export| {export.index, export.name.lchop(ROUTER).to_i} if export.name.starts_with?(ROUTER) }.to_h
      return if routers.empty?
      table = functions(mod)
      size = table.size
      routers.each_value do |number|
        start = address(mod, "#{TWINS}#{number}")
        copy = table.dup
        each_pair(mod, start) { |function, twin| copy[function] = table[twin] }
        add(mod, copy, size * (number + 1))
      end
      limit = size * (routers.size + 1)
      mod.tables[0] = AST::Table.new(::Awsm::Types::TableType.new(::Awsm::Types::Limits.new(limit, limit), mod.tables[0].table_type.elem_type))
      mod.functions.map! { |function| AST::Function.new(function.type_idx, function.locals, route(function.body, routers, size)) }
      mod.exports.reject! { |export| export.name.starts_with?(ROUTER) || export.name.starts_with?(TWINS) }
    end

    # What is in the table.
    private def self.functions(mod : AST::Module) : Array(UInt32?)
      raise BuildError.new("the program has several tables") unless mod.tables.size == 1
      table = Array(UInt32?).new(mod.tables[0].table_type.limits.min, nil)
      mod.elements.each do |element|
        next unless element.mode.active? && (start = constant(element.offset))
        element.init.each_with_index do |value, i|
          function = value[0]?
          table[start + i] = function.func_idx if function.is_a?(AST::RefFuncInstruction)
        end
      end
      table
    end

    # Extracts the `i32.const` value from a single-instruction *expression*, if any.
    private def self.constant(expression : AST::Expression?) : UInt32?
      value = expression.try(&.first?)
      value.value.to_u32! if value.is_a?(AST::I32ConstInstruction)
    end

    # Returns the linear-memory address of the exported constant global *name* in
    # *mod*, or raises `BuildError`.
    private def self.address(mod : AST::Module, name : String) : UInt32
      export = mod.exports.find { |candidate| candidate.name == name }
      (export && constant(mod.globals[export.index - mod.import_global_count].init)) || raise BuildError.new("the program does not have #{name}")
    end

    # Yields the numbers of functions and their twins, which are in constant data.
    private def self.each_pair(mod : AST::Module, address : UInt32, & : UInt32, UInt32 ->) : Nil
      mod.data.each do |segment|
        start = constant(segment.offset)
        next unless start && start <= address < start + segment.init.size
        io = IO::Memory.new(segment.init[address - start..])
        while (function = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)) != 0
          yield function, io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        end
        return
      end
      raise BuildError.new("the program does not say which procs have twins")
    end

    # Adds segments for functions from a position in the table. Between them, it is empty.
    private def self.add(mod : AST::Module, functions : Array(UInt32?), position : Int32) : Nil
      type = mod.elements.first.elem_type
      functions.each_with_index.chunk_while { |(before, _), (after, _)| before.nil? == after.nil? }.each do |chunk|
        next if chunk[0][0].nil?
        init = chunk.compact_map { |function, _| [AST::RefFuncInstruction.new(function)] of Instruction if function }
        mod.elements << AST::Element.active(0_u32, [AST::I32ConstInstruction.new(position + chunk[0][1])] of Instruction, type, init)
      end
    end

    # Rewrites calls to router functions in *body* into table-index offsets based
    # on *routers* and the original table *size*.
    private def self.route(body : AST::Expression, routers : Hash(UInt32, Int32), size : Int32) : AST::Expression
      output = AST::Expression.new(body.size)
      body.each do |instruction|
        case instruction
        when AST::BlockInstruction
          output << AST::BlockInstruction.new(instruction.opcode, instruction.block_type, route(instruction.body, routers, size))
        when AST::TryTableInstruction
          output << AST::TryTableInstruction.new(instruction.block_type, instruction.catches, route(instruction.body, routers, size))
        when AST::CallInstruction
          if number = routers[instruction.func_idx]?
            output << AST::I32ConstInstruction.new(size * (number + 1)) << AST::SimpleInstruction.new(Op::I32Add)
          else
            output << instruction
          end
        else
          output << instruction
        end
      end
      output
    end
  end
end
