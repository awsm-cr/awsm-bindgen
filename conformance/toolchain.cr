# Compiles programs for this system and components, and fetches wasmtime to run them.
require "./corpus"
require "../src/awsm/bindgen/build/downloads"

class Toolchain
  private WASMTIME = "https://github.com/bytecodealliance/wasmtime/releases/download/v52.0.1/"

  # Hashes of wasmtime by system.
  private SYSTEMS = {
    "x86_64-linux"  => "d9ba28a44c5eef07c6ca9290264433087895a601aef48ba7ea37d92922fdca9b",
    "aarch64-linux" => "58149ae79333e859908004dfeeac34648bf47b69a82e255a7971693365f829ca",
    "aarch64-macos" => "3b4db97627b6f58737f9fda994a861a49a38044382eaf357625233361fa57ef3",
  }

  # Where programs are built.
  getter output : String

  # *work* is where inputs, caches and tools are kept.
  def initialize(@work : String, @output : String)
    @downloads = Awsm::Bindgen::Downloads.new(File.join(@work, "downloads"), STDOUT)
  end

  # Where components find files before those of Crystal and this shard, if anywhere.
  property library : String?

  # The program `awsm-bindgen`.
  property bindgen : String { program("awsm-bindgen", "src/main.cr") }

  # The program `wasmtime`.
  getter wasmtime : String do
    system = {{ (flag?(:aarch64) ? "aarch64" : "x86_64") + (flag?(:darwin) ? "-macos" : "-linux") }}
    digest = SYSTEMS[system]? || Driver.fail("there is no hash of wasmtime for #{system}")
    File.join(unpack("wasmtime-52.0.1", "#{WASMTIME}wasmtime-v52.0.1-#{system}.tar.xz", digest), "wasmtime")
  end

  getter wasm_tools : String { Driver.tool("WASM_TOOLS", "wasm-tools") }

  # Returns the directory in an archive, which is fetched if it is not there.
  def unpack(name : String, url : String, digest : String) : String
    @downloads.unpack(Awsm::Bindgen::Downloads::Release.new(name, url, digest))
  end

  # Builds a program for this system from a source of this shard. Returns its path.
  def program(name : String, source : String) : String
    target = File.join(@output, name)
    Driver.run!("crystal", ["build", File.expand_path(source, Corpus::SHARD), "-o", target], env: Corpus.environment(@work, name), chdir: Corpus::SHARD)
    target
  end

  # Makes the component *target* with `awsm-bindgen build`. Returns what went wrong.
  def component(source : String, target : String, cache : String, flags : Array(String) = [] of String) : String?
    Dir.mkdir_p(File.dirname(target))
    # Nothing may take the result of another run for that of this one.
    File.write(target, "")
    environment = Corpus.environment(@work, cache).merge({"AWSM_BINDGEN_TOOLS" => File.join(@work, "tools")})
    library.try { |first| environment["CRYSTAL_PATH"] = "#{first}#{Process::PATH_DELIMITER}#{environment["CRYSTAL_PATH"]}" }
    outcome = Driver.run(bindgen, ["build", source, "-o", target, "--error-trace", *flags], env: environment)
    # The linker only warns about functions whose types do not match.
    return if outcome.success? && !outcome.error.includes?("warning: function signature mismatch")
    "does not compile (#{outcome.ending}):\n#{Toolchain.last(outcome.output)}#{Toolchain.last(outcome.error)}"
  end

  # Whether `wasm-tools` finds a component valid. Returns what it says otherwise.
  def invalid?(component : String) : String?
    outcome = Driver.run(wasm_tools, ["validate", "--features", "all", component], timeout: 1.minute)
    outcome.success? ? nil : "is invalid: #{outcome.ending}: #{outcome.error}"
  end

  # The end of what a program printed.
  def self.last(text : String) : String
    text.size > 3000 ? text[-3000..] : text
  end
end
