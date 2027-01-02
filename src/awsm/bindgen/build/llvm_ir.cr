module Awsm::Bindgen
  # :nodoc:
  # Changes the LLVM IR of a Crystal program so that it can be compiled to
  # WebAssembly with exceptions.
  #
  # Crystal generates the same code for WebAssembly as for other systems: calls
  # that can raise are `invoke`s, which continue at a `landingpad` after an
  # exception. WebAssembly has no landing pads, and LLVM ignores them. What it does
  # support are the instructions for funclets. So each landing pad becomes one that
  # does nothing but take the exception and continue with the original code:
  #
  # ```text
  # rescue:
  #   %1 = landingpad %landing_pad cleanup
  # ```
  #
  # turns into
  #
  # ```text
  # rescue:
  #   %awsm.1.switch = catchswitch within none [label %awsm.1.catch] unwind to caller
  # awsm.1.catch:
  #   %awsm.1.pad = catchpad within %awsm.1.switch [ptr null]
  #   %awsm.1.exception = call ptr @llvm.wasm.get.exception(token %awsm.1.pad)
  #   ...
  #   catchret from %awsm.1.pad to label %awsm.1.body
  # awsm.1.body:
  # ```
  #
  # What is thrown is the address of the exception itself.
  class LLVMIR
    # Functions of the standard library that say that exceptions do not work, and
    # what they have to be.
    private REPLACED = {
      "__crystal_personality" => "",
      "__crystal_raise"       => <<-IR,
        define void @__crystal_raise(ptr %exception) noreturn {
          call void @llvm.wasm.throw(i32 0, ptr %exception)
          unreachable
        }
        IR
      "__crystal_get_exception" => <<-IR,
        define i64 @__crystal_get_exception(ptr %exception) alwaysinline {
          %address = ptrtoint ptr %exception to i64
          ret i64 %address
        }
        IR
    }

    # LLVM IR declarations for WebAssembly exception handling and inline assembly
    # defining the exception tag and runtime globals.
    private DECLARATIONS = <<-IR
      declare i32 @__gxx_wasm_personality_v0(...)
      declare void @llvm.wasm.throw(i32 immarg, ptr)
      declare ptr @llvm.wasm.get.exception(token)
      declare i32 @llvm.wasm.get.ehselector(token)
      module asm ".tagtype __cpp_exception i32\\0A.globl __cpp_exception\\0A__cpp_exception:"
      module asm ".globaltype __stack_pointer, i32"
      #{%w(state frames limit due constants held).join('\n') { |name| %(module asm ".globaltype __awsm_#{name}, i32\\0A.globl __awsm_#{name}\\0A__awsm_#{name}:") }}
      IR

    # Functions that Crystal exports although only the program itself calls them.
    private INTERNAL = /\A(?:__.*|_fiber_.*|main)\z/

    # Matches a `wasm-export-name` function attribute.
    private EXPORT = /"wasm-export-name"="([^"]*)"/

    # Matches an LLVM IR identifier (quoted or bare).
    private NAME = /(?:"[^"]*"|[\w.$-]+)/

    # Matches a basic-block label definition at the start of a line.
    private LABEL = /\A(#{NAME}):/

    # Matches a `landingpad` instruction and captures its result name and type.
    private PAD = /\A\s+(%#{NAME}) = landingpad (.+?)(?:, !dbg .*)?\z/

    # Variables of the garbage collector. What is in them may look like addresses of
    # objects. It does not have to look there, so they are put between two others.
    private OWN = /\A@"Awsm::Bindings::Runtime::(?:Heap|Collector)::[^"]*" = .*\bglobal /

    # Functions that only the host calls. A program that is not a component does not need them
    # unless it uses sockets, which are not part of what the C library uses.
    private ALLOCATION = {"cabi_realloc", "cabi_realloc_adapter"}

    @own = [] of String
    @procs = Procs.new

    # Whether the program uses sockets.
    @sockets = false

    # The lines of a function, and labels that stand for others since a landing pad
    # was replaced.
    @function = [] of String
    @renamed = {} of String => String
    @label = ""
    @count = 0

    # Returns the names of what the linker has to export for `Procs`.
    def self.rewrite(input : IO, output : IO, component : Bool) : Array(String)
      new(output, component).rewrite(input)
    end

    # In a `component`, nothing calls the function that starts a program.
    private def initialize(@output : IO, @component : Bool)
    end

    # Rewrites the LLVM IR stream *input* into the configured output IO, returning
    # the symbol names that `wasm-ld` must export for `Procs`.
    protected def rewrite(input : IO) : Array(String)
      @procs.add_functions(input)
      input.rewind
      inside = false
      input.each_line do |line|
        if inside
          add(line)
          next unless line == "}"
          write_function
          inside = false
        elsif line.starts_with?("define ")
          @function << line
          @label = ""
          inside = true
        elsif line.starts_with?("declare ") && line.includes?(%(@"wasi:sockets/))
          @sockets = true
          @output.puts line
        elsif line.matches?(OWN)
          @own << line
        elsif line.starts_with?("@__awsm_own_")
          # Declarations of the two, which are defined at the end.
        else
          line = line.sub(EXPORT) { |text| exported?($1) ? text : "" } if line.starts_with?("attributes ")
          @output.puts line
        end
      end
      write_own unless @own.empty?
      @output.puts DECLARATIONS
      @procs.write(@output)
    end

    # Data stays in this order.
    private def write_own : Nil
      @output.puts "@__awsm_own_start = global i32 0"
      @own.each { |line| @output.puts line }
      @output.puts "@__awsm_own_end = global i32 0"
    end

    # Returns `true` if the WebAssembly export *name* should be kept in the module.
    private def exported?(name : String) : Bool
      return !@component if name == "_start"
      return @component || @sockets if name.in?(ALLOCATION)
      name.starts_with?("__awsm") || !name.matches?(INTERNAL)
    end

    # Adds a line of a function.
    private def add(line : String) : Nil
      # Most lines are instructions, which are indented.
      if line.starts_with?(' ')
        if line.includes?(" = landingpad ") && (match = line.match(PAD))
          return add_pad(match[1], match[2])
        end
        # This was part of the landing pad.
        return if line.starts_with?("          cleanup")
      elsif match = line.match(LABEL)
        @label = match[1]
      end
      @function << @procs.rewrite(line)
    end

    # Replaces a landing pad.
    private def add_pad(value : String, type : String) : Nil
      name = "awsm.#{@count += 1}"
      @renamed["%#{@label}"] = "%#{name}.body"
      @function << <<-IR
          %#{name}.switch = catchswitch within none [label %#{name}.catch] unwind to caller

        #{name}.catch:
          %#{name}.pad = catchpad within %#{name}.switch [ptr null]
          %#{name}.exception = call ptr @llvm.wasm.get.exception(token %#{name}.pad)
          %#{name}.selector = call i32 @llvm.wasm.get.ehselector(token %#{name}.pad)
          catchret from %#{name}.pad to label %#{name}.body

        #{name}.body:
          %#{name}.type = load i32, ptr %#{name}.exception, align 4
          %#{name}.half = insertvalue #{type} undef, ptr %#{name}.exception, 0
          #{value} = insertvalue #{type} %#{name}.half, i32 %#{name}.type, 1
        IR
    end

    # Emits the buffered function (or its `REPLACED` stub), updating its
    # personality function and any `phi` labels renamed by landing-pad lowering.
    private def write_function : Nil
      header = @function[0]
      if replacement = REPLACED.find { |name, _| header.includes?("@#{name}(") }
        @output.puts replacement[1]
      else
        @function[0] = header.sub("personality ptr @__crystal_personality", "personality ptr @__gxx_wasm_personality_v0")
        @function.each { |line| @output.puts(@renamed.empty? ? line : rename(line)) }
      end
      @function.clear
      @renamed.clear
    end

    # Values that come from the block of a landing pad now come from its last part.
    private def rename(line : String) : String
      return line unless line.includes?(" = phi ")
      line.gsub(/, (%#{NAME}) \]/) { |text| (label = @renamed[$1]?) ? ", #{label} ]" : text }
    end
  end
end
