# Builds components from Crystal programs that use sockets, and lets them talk to
# themselves and to servers of this program, on the loopback interface.
#
#     crystal run conformance/network.cr
#
# `network_checks.cr` in `guests` has what TCP, UDP, HTTP, names and pipes have to do.
# Crystal programs for this system have to pass, too, which shows that it is what Crystal
# does elsewhere. `sockets` runs it as a program, with WASI 0.2, and `network` in an
# asynchronous function, with WASI 0.3. Both run in wasmtime and in awsm, with and without
# optimizations, and with garbage collected all the time.
#
# It also checks what happens if the host allows nothing, and lets `sockets` serve requests
# of this program. Everything but Crystal is fetched.
require "http/client"
require "./network_servers"
require "./toolchain"

MODES = {"debug" => [] of String, "release" => ["--release"], "stress" => ["-Dgc_stress"]}

# What `sockets` and `network` print if everything works.
GOOD = "65 checks, 0 failures"

PROGRAMS    = {"bindgen" => "src/main.cr", "awsm" => "lib/awsm-cli/src/cli_main.cr", "native" => "conformance/guests/sockets.cr"}
DENIED      = "Socket::Error: Failed to create socket: Permission denied"
WOULD_BLOCK = "Awsm::Bindings::WouldBlockError: a function that is not asynchronous cannot wait for the host: declare it as `async` in WIT"

# What the two make of a name that must not be looked up.
FORBIDDEN = {"wasmtime" => "Non-recoverable failure in name resolution", "awsm" => "Permission denied"}.transform_values do |reason|
  [DENIED, DENIED, DENIED, DENIED, "Socket::Addrinfo::Error: Hostname lookup for example.com failed: #{reason}", DENIED]
end

modes, jobs, work = [] of String, Math.min(4, System.cpu_count.to_i), File.join(__DIR__, ".work")
OptionParser.parse do |options|
  options.banner = "Usage: network [options]"
  options.on("--mode NAME", "only build this way: #{MODES.keys.join(", ")}") { |name| modes << (MODES.has_key?(name) ? name : Driver.fail("no mode #{name}")) }
  options.on("--work DIRECTORY", "where files are kept") { |directory| work = directory }
  options.on("--jobs N", "compilers to run at once") { |number| jobs = number.to_i }
end
modes = MODES.keys if modes.empty?

class Checks
  getter failures = 0

  def report(label : String, problem : String?) : Nil
    @failures += 1 if problem
    puts "#{label}: #{problem || "good"}"
  end

  # Runs a program, which has to print exactly these lines.
  def check(label : String, command : Array(String), expected : Array(String)) : Nil
    outcome = Driver.run(command[0], command[1..], timeout: 2.minutes)
    good = outcome.success? && outcome.output == expected.join { |line| "#{line}\n" }
    report(label, good ? nil : "#{outcome.output}#{Toolchain.last(outcome.error)}(#{outcome.ending})")
  end

  # The same for a function that returns lines, which wasmtime prints as a list.
  def check_list(label : String, command : Array(String), expected : Array(String)) : Nil
    check(label, command, ["[#{expected.join(", ") { |line| %("#{line}") }}]"])
  end

  # Lets a program serve requests until it is told to stop.
  def serve(label : String, command : Array(String)) : Nil
    process = Process.new(command[0], command[1..], output: Process::Redirect::Pipe, error: Process::Redirect::Inherit)
    ended = Channel(Process::Status).new(1)
    problem = request(process)
    spawn { ended.send(process.wait) }
    select
    when status = ended.receive
      problem ||= "ended with #{status}" unless status.success?
    when timeout(problem ? 0.seconds : 30.seconds)
      process.terminate(graceful: false)
      ended.receive
      problem ||= "did not stop"
    end
    report(label, problem)
  end

  # Returns what was wrong.
  private def request(process : Process) : String?
    process.output.as(IO::FileDescriptor).read_timeout = 1.minute
    url = "http://127.0.0.1:#{process.output.gets.to_s.to_i}"
    paths = (0...8).map { |i| "/#{i}" }
    answers = Driver.map(paths, 4) { |path| get(url, path) }
    return "answered #{answers}" unless answers == paths.map { |path| "GET #{path}" }
    answer = get(url, "/stop")
    "answered #{answer}" unless answer == "GET /stop"
  rescue error : IO::Error | ArgumentError
    error.message
  end

  private def get(url : String, path : String) : String
    client = HTTP::Client.new(URI.parse(url))
    client.read_timeout = 30.seconds
    client.get(path).body
  ensure
    client.try &.close
  end
end

Driver.locked(File.join(work, "network")) do |output|
  start = Time.instant
  tools = Toolchain.new(File.realpath(work), output)
  programs = PROGRAMS.keys.zip(Driver.map(PROGRAMS, jobs) { |(name, source)| tools.program(name, source) }).to_h
  tools.bindgen = programs["bindgen"]

  # Bindings for the component, and for the host that calls it.
  wit = File.join(__DIR__, "guests", "wit")
  { {output, ["--guest"]}, {File.join(output, "hosting"), [] of String} }.each do |directory, kind|
    Dir.mkdir_p(File.join(directory, "generated"))
    Driver.run!(tools.bindgen, kind + ["--world=network", "--output=#{directory}/generated/network.cr", "--dependency=#{Corpus::SHARD}/spec/guests/wit", wit])
  end
  File.copy(File.join(__DIR__, "network_host.cr"), File.join(output, "hosting", "network_host.cr"))
  %w(network_checks network sockets).each { |name| File.copy(File.join(__DIR__, "guests", "#{name}.cr"), File.join(output, "#{name}.cr")) }

  host = ""
  builds = modes.flat_map { |mode| [{"sockets", mode}, {"network", mode}] } + [{"host", ""}]
  Driver.map(builds, jobs) do |(name, mode)|
    if name == "host"
      host = tools.program(name, File.join(output, "hosting", "network_host.cr"))
    elsif error = tools.component(File.join(output, "#{name}.cr"), File.join(output, "#{name}-#{mode}.wasm"), "network-#{name}-#{mode}", MODES[mode])
      Driver.fail("#{name} (#{mode}) #{error}")
    end
  end
  puts "built #{builds.size - 1} components (#{start.elapsed.total_seconds.to_i} s)"

  checks = Checks.new
  ports = Servers.start
  checks.check("this system", [programs["native"], *ports], [GOOD])
  engine = [tools.wasmtime, "run", "-W", "exceptions,component-model-async", "-S", "p3"]
  allowed = engine + ["-S", "inherit-network,allow-ip-name-lookup"]
  awsm = [programs["awsm"], "run"]
  modes.each do |mode|
    sockets, network = File.join(output, "sockets-#{mode}.wasm"), File.join(output, "network-#{mode}.wasm")
    checks.check("#{mode}: program, wasmtime", allowed + [sockets] + ports, [GOOD])
    checks.check("#{mode}: program, awsm", awsm + ["--allow-network", sockets] + ports, [GOOD])
    checks.check_list("#{mode}: asynchronous, wasmtime", allowed + ["--invoke", "check(#{ports})", network], [GOOD])
    checks.check("#{mode}: asynchronous, awsm", [host, network] + ports, [GOOD])
    checks.check_list("#{mode}: not asynchronous, wasmtime", allowed + ["--invoke", "check-now()", network], [WOULD_BLOCK])
    checks.check("#{mode}: not asynchronous, awsm", [host, network, "now"], [WOULD_BLOCK])
    checks.check("#{mode}: forbidden, wasmtime", engine + [sockets, "forbidden"], FORBIDDEN["wasmtime"])
    checks.check("#{mode}: forbidden, awsm", awsm + [sockets, "forbidden"], FORBIDDEN["awsm"])
    checks.check_list("#{mode}: forbidden, asynchronous, wasmtime", engine + ["--invoke", %(check(["forbidden"])), network], FORBIDDEN["wasmtime"])
    checks.check("#{mode}: forbidden, asynchronous, awsm", [host, network, "forbidden"], FORBIDDEN["awsm"])
    checks.serve("#{mode}: serving, wasmtime", allowed + [sockets, "serve"])
    checks.serve("#{mode}: serving, awsm", awsm + ["--allow-network", sockets, "serve"])
  end
  puts "#{checks.failures} failures (#{start.elapsed.total_seconds.to_i} s)"
  exit(checks.failures == 0 ? 0 : 1)
end
