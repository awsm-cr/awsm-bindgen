# Builds components from the Crystal programs in `guests`, and runs them.
#
#     crystal run conformance/guests.cr
#
# - The specs of the bindings for hosts, which otherwise use guests written in Rust, have to
#   pass with `caller` and `implementer` written in Crystal.
# - `driver` passes edge values of every type to a `caller`, which passes them on to an
#   `implementer`, and compares what comes back. The composed component runs in wasmtime,
#   with each combination of guests in Crystal and in Rust, and in awsm.
# - `boss` calls functions of `worker`, several at once, which use fibers, exceptions, and a
#   lot of memory. `late` and `impatient`, in WAT, read arguments late and cancel calls. The
#   composed component runs in both, too.
# - `memory` reads objects that only unusual addresses refer to while garbage is collected,
#   and needs more memory than there is unless that happens. `garbage` checks that nothing
#   stays because something looks like a reference to it, and `large` that large objects
#   find a place nevertheless. `system` checks pipes, signals, what happens instead of
#   starting processes, and procs that stand in for others. All run in wasmtime.
# - None of these uses sockets, so none may import `wasi:sockets`. network.cr tests those.
#
# Every component has to be valid for `wasm-tools`. This is done with and without
# optimizations. Any failure fails the run. Needs `wasm-tools`, on PATH or as WASM_TOOLS;
# everything else is fetched.
require "./toolchain"

KINDS = File.join(Corpus::SHARD, "spec", "guests", "wit")
RUST  = File.join(Corpus::SHARD, "spec", "guests")
OWN   = File.join(__DIR__, "guests", "wit")

# Where the world of a component is defined.
WORLDS = {"caller" => KINDS, "implementer" => KINDS, "driver" => OWN, "environment" => OWN, "boss" => OWN, "worker" => OWN}

# Programs without a world of their own, and what they print.
PROGRAMS = {"system" => "failures: 0\n", "memory" => "wrong: 0\nkept: 30688890, 909090\n", "garbage" => "failures: 0\n",
            "large" => "kept: 90, true\n"}

# How many bytes these get.
MEMORY = 80_000_000

# What `driver` and `boss` return: the number of their checks and no failures.
CHECKS      = 39
CREW_CHECKS = 22

# Components for `boss` that do what no Crystal program does.
WRITTEN = %w(late impatient)

SOURCES = {"awsm-bindgen" => "src/main.cr", "compose" => "conformance/compose.cr", "guests_spec" => "conformance/guests_spec.cr"}
MODES   = {"debug" => [] of String, "release" => ["--release"]}

# Proposals that wasmtime does not enable by itself.
FEATURES = %w(async map error-context fixed-length-lists accessors)

modes, jobs, work = MODES.keys, Math.min(6, System.cpu_count.to_i), File.join(__DIR__, ".work")
OptionParser.parse do |options|
  options.banner = "Usage: guests [options]"
  options.on("--mode NAME", "only build this way: #{MODES.keys.join(", ")}") { |name| modes = [MODES.has_key?(name) ? name : Driver.fail("no mode #{name}")] }
  options.on("--work DIRECTORY", "where files are kept") { |directory| work = directory }
  options.on("--jobs N", "compilers to run at once") { |number| jobs = number.to_i }
end

class Guests
  getter failures = [] of String

  def initialize(@tools : Toolchain, @output : String, @programs : Hash(String, String))
  end

  # Generates bindings and copies the sources.
  def prepare : Nil
    Dir.mkdir_p(File.join(@output, "generated"))
    WORLDS.each do |world, package|
      dependencies = package == KINDS ? [] of String : ["--dependency=#{KINDS}"]
      Driver.run!(@tools.bindgen, ["--guest", "--world=#{world}", "--output=#{@output}/generated/#{world}.cr", *dependencies, package])
    end
    (WORLDS.keys + PROGRAMS.keys).each { |name| File.copy(File.join(__DIR__, "guests", "#{name}.cr"), File.join(@output, "#{name}.cr")) }
    WRITTEN.each { |name| Driver.run!(@tools.wasm_tools, ["parse", File.join(__DIR__, "guests", "#{name}.wat"), "-o", component(".", name)]) }
  end

  def component(mode : String, name : String) : String
    File.join(@output, mode, "#{name}.wasm")
  end

  def build(name : String, mode : String) : Nil
    target = component(mode, name)
    error = @tools.component(File.join(@output, "#{name}.cr"), target, "#{name}-#{mode}", MODES[mode]) || @tools.invalid?(target)
    Driver.fail("#{name} (#{mode}) #{error}") if error
    return unless Driver.run!(@tools.wasm_tools, ["component", "wit", target]).output.includes?("wasi:sockets")
    Driver.fail("#{name} (#{mode}) imports sockets that it does not use")
  end

  def run(mode : String) : Nil
    places = {"Crystal" => mode, "Rust" => RUST}
    places.each do |caller, calling|
      places.each do |implementer, implementing|
        rust = "Rust".in?(caller, implementer)
        parts = [component(mode, "driver"), part(calling, "caller"), part(implementing, "implementer"), component(mode, "environment")]
        call("#{mode}: #{caller} caller, #{implementer} implementer", component(mode, rust ? "mixed" : "composed"), parts, CHECKS)
      end
    end
    crew = [component(mode, "boss"), *WRITTEN.map { |name| component(".", name) }, *%w(worker environment implementer).map { |name| component(mode, name) }]
    call("#{mode}: fibers", component(mode, "crew"), crew, CREW_CHECKS)
    PROGRAMS.each { |name, expected| run_program(name, mode, expected) }
    run_specs(mode)
  end

  private def part(place : String, name : String) : String
    place == RUST ? File.join(RUST, "#{name}.wasm") : component(place, name)
  end

  # Composes the parts and calls `check` in wasmtime.
  private def call(label : String, composed : String, parts : Array(String), count : Int32) : Nil
    File.write(composed, "")
    Driver.run!(@programs["compose"], [composed, *parts])
    @tools.invalid?(composed).try { |error| Driver.fail("#{label} #{error}") }
    features = FEATURES.join(',') { |name| "component-model-#{name}" }
    outcome = Driver.run(@tools.wasmtime, ["run", "-W", features, "--invoke", "check()", composed], timeout: 1.minute)
    report("wasmtime, #{label}", outcome, outcome.output == "(#{count}, [])\n")
  end

  private def run_program(name : String, mode : String, expected : String) : Nil
    outcome = Driver.run(@tools.wasmtime, ["run", "-W", "exceptions,max-memory-size=#{MEMORY}", component(mode, name)], timeout: 2.minutes)
    report("wasmtime, #{mode}: #{name}", outcome, outcome.output == expected)
  end

  # The specs run the components in awsm.
  private def run_specs(mode : String) : Nil
    environment = {"AWSM_GUESTS" => File.join(@output, mode), "CHECKS" => CHECKS.to_s, "CREW_CHECKS" => CREW_CHECKS.to_s}
    outcome = Driver.run(@programs["guests_spec"], timeout: 2.minutes, env: environment)
    summary = outcome.output[/\d+ examples, .*/]?
    puts "awsm, #{mode}: #{summary || "no result"}"
    @failures << "awsm, #{mode}: #{Toolchain.last(outcome.output)}#{Toolchain.last(outcome.error)}" unless outcome.success? && summary
  end

  private def report(label : String, outcome : Driver::Outcome, good : Bool) : Nil
    puts "#{label}: #{outcome.output.split.join(' ')}"
    @failures << "#{label}: #{outcome.output}#{Toolchain.last(outcome.error)}(#{outcome.ending})" unless good && outcome.success?
  end
end

Driver.locked(File.join(work, "components")) do |output|
  start = Time.instant
  tools = Toolchain.new(File.realpath(work), output)
  programs = SOURCES.keys.zip(Driver.map(SOURCES, jobs) { |(name, source)| tools.program(name, source) }).to_h
  tools.bindgen = programs["awsm-bindgen"]
  guests = Guests.new(tools, output, programs)
  guests.prepare
  builds = (WORLDS.keys + PROGRAMS.keys).cartesian_product(modes)
  Driver.map(builds, jobs) { |(name, mode)| guests.build(name, mode) }
  puts "built #{builds.size} components (#{start.elapsed.total_seconds.to_i} s)"

  modes.each { |mode| guests.run(mode) }
  Driver.report(guests.failures)
  puts "#{guests.failures.size} failures (#{start.elapsed.total_seconds.to_i} s)"
  exit(guests.failures.empty? ? 0 : 1)
end
