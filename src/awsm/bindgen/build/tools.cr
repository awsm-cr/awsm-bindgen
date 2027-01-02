require "./downloads"

module Awsm::Bindgen
  # :nodoc:
  # What it takes to compile Crystal to WebAssembly besides Crystal itself.
  #
  # Releases of these are downloaded when they are needed for the first time. Their
  # hashes are known, so that they cannot be anything else.
  class Tools
    # Base download URL prefix for WASI SDK release archives.
    private SDK = "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-35/wasi-sdk-35.0-"

    # The WASI SDK by system. It has a compiler for LLVM IR and C, a linker and a C
    # library.
    private SDKS = {
      "arm64-linux"  => "9f80f1cf1a9fcbcd205a9ac1f0a73b3e979b1f21a91838969429a4fd6401c76d",
      "arm64-macos"  => "257b6c4cf1fa06006418c59e7c53a5ccf7d7020a8f18698ddef5550c17db3109",
      "x86_64-linux" => "92848e3c1e3ba924d88489232ab916af7e7ff143ae9dd5f0e437ee0ba4e88d72",
      "x86_64-macos" => "6499bc021cfe4d9130505ea54e3fa2334c994db8839051fb400eefbbe55f3b52",
    }

    # Base download URL prefix for Wasmtime WASI preview 1 adapter modules.
    private WASMTIME = "https://github.com/bytecodealliance/wasmtime/releases/download/v52.0.1/wasi_snapshot_preview1."

    # Modules that implement the version of WASI that the C library uses by means of
    # the one for components.
    private ADAPTERS = {
      "reactor" => "9032d5cc47f31ddeeba5bea0ec40586e2757ff80a04c3e4f6deca95f7b93d57f",
      "command" => "e4ce74157b24d8cfee1c110bf43fa4b036c61483796f7fe6311d42bd818128a6",
    }

    # The library behind `Regex`. It is C, so it is compiled here, once.
    private PCRE2 = Downloads::Release.new("pcre2-10.50", "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.50/pcre2-10.50.tar.gz", "6b82c13aec938cc8187e31d067277160ebd2262524c3ecd2dbf392511d623e4d")

    # Its sources that make up the library for strings of bytes. It has no compiler
    # for WebAssembly, so patterns are interpreted.
    private PCRE2_SOURCES = %w(auto_possess chartables chkdint compile compile_cgroup compile_class config context convert dfa_match error extuni find_bracket jit_compile maketables match match_data match_next newline ord2utf pattern_info script_run serialize string_utils study substitute substring tables ucd valid_utf xclass)

    # Files that a configuration script would make of others.
    private PCRE2_FILES = {"config.h.generic" => "config.h", "pcre2.h.generic" => "pcre2.h", "pcre2_chartables.c.dist" => "pcre2_chartables.c"}

    @downloads : Downloads

    # Creates a tool manager caching downloads in *directory* and writing progress
    # logs to *log*.
    def initialize(directory : String = Tools.default_directory, @log : IO = STDERR)
      @downloads = Downloads.new(directory, @log)
    end

    # Returns the default cache directory for downloaded build tools, honoring
    # `AWSM_BINDGEN_TOOLS` and `XDG_CACHE_HOME`.
    def self.default_directory : String
      ENV["AWSM_BINDGEN_TOOLS"]?.presence || File.join(ENV["XDG_CACHE_HOME"]?.presence || Path.home.join(".cache").to_s, "awsm-bindgen")
    end

    # The directory of the WASI SDK.
    getter sdk : String do
      system = {{ (flag?(:aarch64) ? "arm64" : flag?(:x86_64) ? "x86_64" : "other") + (flag?(:darwin) ? "-macos" : flag?(:linux) ? "-linux" : "-other") }}
      digest = SDKS[system]? || raise BuildError.new("there is no WASI SDK for this system")
      @downloads.unpack(Downloads::Release.new("wasi-sdk-35", "#{SDK}#{system}.tar.gz", digest))
    end

    # A program of the WASI SDK.
    def program(name : String) : String
      File.join(sdk, "bin", name)
    end

    # The library with what compiled code needs that WebAssembly has no
    # instructions for.
    def builtins : String
      path = File.join("lib", "wasm32-unknown-wasip1", "libclang_rt.builtins.a")
      Dir.glob(File.join(sdk, "lib", "clang", "*", path)).first? || raise BuildError.new("the WASI SDK in #{sdk} has no #{path}")
    end

    # The directory of the C library.
    def libraries : String
      File.join(sdk, "share", "wasi-sysroot", "lib", "wasm32-wasip1")
    end

    # A directory with the library that `Regex` needs.
    def pcre2 : String
      # What the SDK is belongs to the name, as another one may compile it differently.
      @downloads.fetch(PCRE2, "-#{File.basename(sdk)}") do |file, target|
        directory = "#{target}-source"
        @downloads.extract(PCRE2, file, directory)
        source = File.join(directory, Dir.children(directory).first, "src")
        PCRE2_FILES.each { |from, to| File.copy(File.join(source, from), File.join(source, to)) }
        @log.puts "Compiling PCRE2"
        execute("clang", ["--target=wasm32-wasip1", "-O2", "-w", "-DHAVE_CONFIG_H", "-DPCRE2_CODE_UNIT_WIDTH=8", "-DPCRE2_STATIC", "-DSUPPORT_UNICODE", "-I.", "-c", *PCRE2_SOURCES.map { |name| "pcre2_#{name}.c" }], source)
        Dir.mkdir(target)
        execute("llvm-ar", ["rcs", File.join(target, "libpcre2-8.a"), *PCRE2_SOURCES.map { |name| "pcre2_#{name}.o" }], source)
      end
    end

    # The path of the adapter for a `reactor`, which only has functions that a host
    # calls, or a `command`, which is a program.
    def adapter(kind : String) : String
      name = "wasi_snapshot_preview1.#{kind}-52.wasm"
      @downloads.fetch(Downloads::Release.new(name, "#{WASMTIME}#{kind}.wasm", ADAPTERS[kind])) { |file, target| File.rename(file, target) }
    end

    # Runs a program of the WASI SDK.
    private def execute(name : String, arguments : Array(String), directory : String) : Nil
      status = Process.run(program(name), arguments, chdir: directory, output: @log, error: @log)
      raise BuildError.new("#{name} failed") unless status.success?
    end
  end
end
