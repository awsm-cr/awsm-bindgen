# Runs specs of Crystal's standard library in WebAssembly.
#
#     crystal run conformance/stdlib.cr -- --mode release --group fibers --group io
#
# Exceptions, fibers, channels, the garbage collector and everything built on them have to
# do what the specs in Crystal's own repository say, in wasmtime and in awsm. The specs of
# a group become one component.
#
# Examples that cannot pass are listed in stdlib_groups.cr with the reason. Any other
# failure fails the run, and so does one of these that passes. Needs Crystal 1.22;
# everything else is fetched.
require "./stdlib_groups"
require "./toolchain"

VERSION  = "1.22.3"
DIGEST   = "90f2613cc004d5734fe0a0364c3fcac3918e3a50e357ae33bdcb506ac44fcbb1"
MODES    = {"debug" => [] of String, "release" => ["--release"], "stress" => ["-Dgc_stress"]}
ATTEMPTS = 3

mode, groups, jobs, work = "debug", [] of String, Math.min(4, System.cpu_count.to_i), File.join(__DIR__, ".work")
OptionParser.parse do |options|
  options.banner = "Usage: stdlib [options]"
  options.on("--mode NAME", "debug, release, or stress, which collects garbage all the time") { |name| mode = MODES.has_key?(name) ? name : Driver.fail("no mode #{name}") }
  options.on("--group NAME", "only these: #{Groups::SPECS.keys.join(", ")}") { |name| groups << (Groups::SPECS.has_key?(name) ? name : Driver.fail("no group #{name}")) }
  options.on("--work DIRECTORY", "where files are kept") { |directory| work = directory }
  options.on("--jobs N", "compilers to run at once") { |number| jobs = number.to_i }
end
groups = Groups::SPECS.keys if groups.empty?

# A program that runs components, and what it needs to give them a network.
record Engine, command : Array(String), network : Array(String)

class Group
  getter report = [] of String
  getter? good = true

  @known : Set(String)

  def initialize(@name : String, @source : String, @output : String)
    @known = Groups::KNOWN[@name]?.try(&.keys.to_set) || Set(String).new
  end

  # Compiles the specs and runs them everywhere.
  def check(tools : Toolchain, cache : String, flags : Array(String), engines : Hash(String, Engine)) : self
    program, component = File.join(@output, "#{@name}.cr"), File.join(@output, "#{@name}.wasm")
    files = [File.join(@source, "spec", "std", "spec_helper"), File.join(__DIR__, "stdlib_support")]
    files += Groups::SPECS[@name].map { |spec| File.join(@source, "spec", "std", "#{spec}_spec") }
    requires = files.map { |file| %(require "./#{Path[file].relative_to(@output)}"\n) }
    File.write(program, %(require "awsm-bindgen/runtime"\n#{Groups::PREPARATIONS[@name]?}#{requires.join}))
    if error = tools.component(program, component, cache, flags)
      @report << "#{@name}: #{error}"
      @good = false
      return self
    end
    @report << "#{@name}: #{File.size(component) // 1024} KB"
    engines.each { |name, engine| run(name, engine, component) }
    self
  end

  private def run(name : String, engine : Engine, component : String) : Nil
    ATTEMPTS.times do |attempt|
      start = Time.instant
      outcome = run(engine, component, "#{@name}-#{name}")
      text = outcome.output
      summary = text[/(?m)^\d+ examples, .*/]?
      failed = text.scan(/(?m)^crystal spec \S+ # (.*)/).map(&.[1]).to_set - Groups::EITHER
      @report << "  #{name}: #{summary || "no result (#{outcome.ending})"} (#{start.elapsed.total_seconds.round(1)} s)#{", #{@known.size} known" unless @known.empty?}"
      unexpected = failed - @known
      next if summary && !unexpected.empty? && (unexpected - Groups::TIMED).empty? && attempt + 1 < ATTEMPTS
      return if summary && failed == @known
      @good = false
      @report << "#{Toolchain.last(text)}#{Toolchain.last(outcome.error)}\n  unexpected: #{unexpected}, now passing: #{summary ? @known - failed : "?"}"
      return
    end
  end

  # The specs read files of Crystal's repository, and write temporary ones. Those tagged as
  # slow need gigabytes of memory.
  private def run(engine : Engine, component : String, name : String) : Driver::Outcome
    files = File.join(@output, "files", name)
    Dir.mkdir_p(files)
    network = @name.in?("sockets", "http") ? engine.network : [] of String
    arguments = [*network, "--dir", ".", "--dir", "#{files}::/tmp", "--env", "TMPDIR=/tmp", component, "--tag", "~slow"]
    Driver.run(engine.command[0], engine.command[1..] + arguments, chdir: @source)
  end
end

Driver.locked(File.join(work, "stdlib-#{mode}")) do |output|
  start, work = Time.instant, File.realpath(work)
  tools = Toolchain.new(work, output)
  source = tools.unpack("crystal-#{VERSION}", "https://github.com/crystal-lang/crystal/archive/refs/tags/#{VERSION}.tar.gz", DIGEST)
  programs = {"awsm-bindgen" => "src/main.cr", "awsm" => "lib/awsm-cli/src/cli_main.cr"}
  tools.bindgen, awsm = Driver.map(programs, jobs) { |(name, path)| tools.program(name, path) }
  # Some specs need `openssl` for a few examples only.
  tools.library = File.join(output, "stubs")
  Dir.mkdir_p(File.join(output, "stubs"))
  File.write(File.join(output, "stubs", "openssl.cr"), "")

  engines = {
    "wasmtime" => Engine.new([tools.wasmtime, "run", "-W", "exceptions=y"], ["-S", "inherit-network,allow-ip-name-lookup"]),
    "awsm"     => Engine.new([awsm, "run"], ["--allow-network"]),
  }
  results = Driver.map(groups, jobs) do |name|
    group = Group.new(name, source, output).check(tools, "stdlib-#{name}-#{mode}", MODES[mode], engines)
    puts group.report.join('\n')
    group.good?
  end
  puts "#{results.count(false)} failures (#{start.elapsed.total_seconds.to_i} s)"
  exit(results.all? ? 0 : 1)
end
