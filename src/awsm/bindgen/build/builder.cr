module Awsm::Bindgen
  # :nodoc:
  # Compiles a Crystal program to a component.
  class Builder
    # How to compile.
    class Options
      # The files of the program.
      property sources = [] of String

      # Where the component goes; by default, it is named after the program.
      property output : String?

      # Whether to optimize.
      property? release = false

      # Whether to stop at the core module.
      property? core = false

      # Arguments passed to the Crystal compiler, such as `-Dflag`.
      property compiler_flags = [] of String

      # Arguments passed to `wasm-ld`, such as library search paths and `-l` flags.
      property link_flags = [] of String
    end

    # What the C compiler and that for LLVM IR should use.
    private TARGET = {"--target=wasm32-wasip1", "-mexception-handling", "-fwasm-exceptions", "-mllvm", "-wasm-use-legacy-eh=false"}

    # The size of the stack that the main fiber has. It is before all other memory,
    # so that using too much traps.
    private STACK = {"-z", "stack-size=1048576", "--stack-first"}

    # Creates a builder with *options*, using *tools* for the WASI SDK and adapters
    # and writing tool output to *log*.
    def initialize(@options : Options, @tools : Tools, @log : IO = STDERR)
    end

    # Returns the path of the component.
    def build : String
      source = @options.sources.first? || raise BuildError.new("no program to compile")
      output = @options.output || File.basename(source, ".cr") + ".wasm"
      directory = File.tempname("awsm-bindgen")
      # Others must not be able to change what is compiled.
      Dir.mkdir(directory, 0o700)
      begin
        module_path = link(directory, compile(directory))
        core = interruptible(File.open(module_path, &.getb_to_end))
        File.write(output, @options.core? ? core : component(core))
      ensure
        FileUtils.rm_rf(directory)
      end
      output
    end

    # Whether a program defines a component rather than something to run: bindings
    # define this function.
    private def component?(ir : String) : Bool
      File.each_line(ir) do |line|
        return true if line.starts_with?("attributes ") && line.includes?(%("wasm-export-name"="_initialize"))
      end
      false
    end

    # Compiles the program to an object file. Returns flags for libraries that it
    # needs, too.
    private def compile(directory : String) : Array(String)
      base = File.join(directory, "program")
      command = ["build", "--cross-compile", "--target", "wasm32-unknown-wasi", "--emit", "llvm-ir", "--no-debug", "-Dwithout_mt", "-Dawsm_bindgen", "-o", base]
      # Optimizing is up to the compiler of the WASI SDK. Code can still ask for it.
      command << "-Drelease" if @options.release?
      # Nobody has these libraries for WebAssembly by default, and much of what uses them
      # can do without.
      flags = @options.link_flags
      command << "-Dwithout_openssl" unless flags.any?(&.includes?("crypto"))
      command << "-Dwithout_zlib" unless flags.any?(&.includes?("-lz"))
      command.concat(@options.compiler_flags).concat(@options.sources)
      # Libraries of this system are of no use, except for programs that macros run.
      environment = {"PKG_CONFIG_LIBDIR" => directory, "PKG_CONFIG_PATH" => nil, "CRYSTAL_PATH" => search_path(directory)}
      linker = run(crystal, command, environment)
      @component = component?("#{base}.ll")
      File.open("#{base}.ll") do |input|
        File.open("#{base}.rewritten.ll", "w") { |output| @exports = LLVMIR.rewrite(input, output, @component) }
      end
      run(@tools.program("clang"), [*TARGET, @options.release? ? "-O3" : "-O1", "-Wno-override-module", "-c", "#{base}.rewritten.ll", "-o", "#{base}.o"])
      # Commands that look for a library fall back to its usual name.
      flags = (linker.lines.last? || "").gsub(/`.*?printf %s '(.*?)'`/) { $1 }
      Process.parse_arguments(flags).skip_while(&.!= "-lc").skip(1) - native_directories
    end

    # Flags for the directories with libraries of this system.
    private def native_directories : Array(String)
      run(crystal, {"env", "CRYSTAL_LIBRARY_PATH"}).chomp.split(Process::PATH_DELIMITER).map { |path| "-L#{path}" }
    end

    # Returns the Crystal compiler executable from `CRYSTAL` or `"crystal"`.
    private def crystal : String
      ENV["CRYSTAL"]?.presence || "crystal"
    end

    # Standard library files that require `LEFT_OUT` files first because Crystal
    # omits them on WebAssembly targets.
    private INCOMPLETE = {"http", "http/client", "http/server", "http/web_socket"}

    # Standard library files omitted on WebAssembly that `INCOMPLETE` depends on.
    private LEFT_OUT = {"http/request", "http/client/response"}

    # Where Crystal looks for files. A directory with replacements comes first.
    private def search_path(directory : String) : String
      path = run(crystal, {"env", "CRYSTAL_PATH"}).chomp
      replacements = File.join(directory, "replacements")
      Dir.mkdir_p(File.join(replacements, "io"))
      Dir.mkdir_p(File.join(replacements, "http"))
      # Crystal's sockets need this for WebAssembly, but it is not there any more.
      File.touch(File.join(replacements, "io", "evented.cr"))
      if library = path.split(Process::PATH_DELIMITER).map { |entry| File.expand_path(entry) }.find { |entry| File.exists?(File.join(entry, "http", "client.cr")) }
        INCOMPLETE.each do |name|
          target = File.join(replacements, "#{name}.cr")
          # Only relative paths can lead out of the directories that Crystal searches.
          from = Path[library].relative_to(File.dirname(File.expand_path(target)))
          File.write(target, {*LEFT_OUT, name}.join { |file| "require #{File.join(".", from, file).inspect}\n" })
        end
      end
      "#{replacements}#{Process::PATH_DELIMITER}#{path}"
    end

    @component = false

    # What the linker has to export besides what `Interruption` needs.
    @exports = [] of String

    # Links the compiled object file in *directory* with *libraries* and the WASI
    # sysroot into a core WebAssembly module, returning its path.
    private def link(directory : String, libraries : Array(String)) : String
      output = File.join(directory, "program.wasm")
      entry = @component ? "--no-entry" : "--entry=_start"
      run(@tools.program("wasm-ld"), [File.join(directory, "program.o"), "-o", output, entry, *STACK, *(Interruption::EXPORTS.to_a + @exports).map { |name| "--export=#{name}" }, "-L#{@tools.libraries}", *@options.link_flags, *regex(libraries), *libraries, "-lc", @tools.builtins])
      output
    end

    # Where the library for `Regex` is, if a program uses that.
    private def regex(libraries : Array(String)) : Array(String)
      libraries.includes?("-lpcre2-8") ? ["-L#{@tools.pcre2}"] : [] of String
    end

    # Changes the module so that it can have fibers and collect garbage.
    private def interruptible(core : Bytes) : Bytes
      mod = Binary::Parser.parse(core)
      Procs.link(mod)
      Interruption.apply(mod)
      Binary::Encoder.encode(mod)
    end

    # Wraps the core WebAssembly module *core* into a WebAssembly component using
    # the appropriate WASI preview 1 adapter and any needed runtime world metadata.
    private def component(core : Bytes) : Bytes
      kind = @component ? "reactor" : "command"
      adapter = File.open(@tools.adapter(kind), &.getb_to_end)
      mod = Binary::Parser.parse(core)
      # What a program needs besides this and how it is run is up to the adapter.
      core = with_world(core, "program", "package awsm:program; world program {}") unless Component::WIT::Componentizer.metadata?(mod)
      WORLDS.each do |(name, prefix, version), wit|
        next unless mod.imports.any? { |import| import.module_name.starts_with?(prefix) && import.module_name.ends_with?(version) }
        core = with_world(core, name, wit)
      end
      Component::WIT::Componentizer.componentize(core, {"wasi_snapshot_preview1" => adapter})
    end

    # Worlds with what the runtime imports itself, along with the interfaces that tell whether it
    # does. They only have the functions that it uses.
    private WORLDS = {
      {"timers", "wasi:clocks/", "@0.3.0"}    => {{ read_file("#{__DIR__}/worlds/timers.wit") }},
      {"sockets", "wasi:sockets/", "@0.2.12"} => {{ read_file("#{__DIR__}/worlds/sockets-0.2.wit") }},
      {"sockets", "wasi:sockets/", "@0.3.0"}  => {{ read_file("#{__DIR__}/worlds/sockets-0.3.wit") }},
    }

    # Says that a program was written for a world, too.
    private def with_world(core : Bytes, name : String, wit : String) : Bytes
      name = "#{Component::WIT::ModuleMetadata::SECTION}:awsm-#{name}"
      world = Component::WIT.parse(wit).world(nil)
      content = IO::Memory.new
      LEB128.write_u32(content, name.bytesize.to_u32)
      content << name
      content.write(Component::WIT::ModuleMetadata.encode(world))
      output = IO::Memory.new
      output.write(core)
      output.write_byte(0)
      LEB128.write_u32(output, content.size.to_u32)
      output.write(content.to_slice)
      output.to_slice
    end

    # Runs a program, and returns what it prints. What it says about problems is
    # passed on.
    private def run(program : String, arguments : Enumerable(String), environment : Process::Env = nil) : String
      output = IO::Memory.new
      errors = IO::Memory.new
      status = Process.run(program, arguments.to_a, env: environment, output: output, error: errors)
      @log << errors
      raise BuildError.new("#{File.basename(program)} failed") unless status.success?
      output.to_s
    rescue error : File::NotFoundError
      raise BuildError.new("cannot run #{program}: #{error.message}")
    end
  end
end
