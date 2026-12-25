# Generates bindings for random WIT packages with hostile names, and compiles them.
#
#     crystal run conformance/fuzz.cr -- --seed 1 --count 100
#     crystal run conformance/fuzz.cr -- --seed 1 --count 100 --guest
#
# Names are keywords of Crystal, methods that every object has, constants of the standard
# library, what generated code itself uses, and names that are nearly the same.
# Documentation contains what could end a comment or start a macro. For each world,
# bindings for hosts are compiled, linked with a component and instantiated, as run.cr
# does, and with --guest those for guests are checked by the compiler. Code that does not
# compile fails the run, as does code that the formatter would change and a package that
# wasm-tools takes and awsm-bindgen does not.
#
# Packages depend only on --seed. Needs `wasm-tools`, on PATH or as WASM_TOOLS.
require "./worlds"
require "./random_package"

seed, count, guest, jobs, work = 1, 50, false, Math.min(6, System.cpu_count.to_i), File.join(__DIR__, ".work", "fuzz")
OptionParser.parse do |options|
  options.banner = "Usage: fuzz [options]"
  options.on("--seed N", "number of the first package (1)") { |number| seed = number.to_i }
  options.on("--count N", "packages to generate (50)") { |number| count = number.to_i }
  options.on("--guest", "check bindings for guests instead of hosts") { guest = true }
  options.on("--work DIRECTORY", "where files are kept") { |directory| work = directory }
  options.on("--jobs N", "compilers to run at once") { |number| jobs = number.to_i }
end

# Writes the package with a number. Returns its path, or nil if it contradicts itself.
def package(number : Int32, tools : Toolchain, directory : String) : String?
  path = File.join(directory, "#{number}.wit")
  File.write(path, RandomPackage.new(number).text)
  outcome = Driver.run(tools.wasm_tools, ["component", "wit", "--all-features", path])
  return path if outcome.success?
  return if outcome.error.includes?("depends on an interface in incompatible ways")
  Driver.fail("#{path} is not valid: #{outcome.error}")
end

# Lets the compiler check bindings for guests, without making code.
def check(worlds : Worlds, work : String, jobs : Int32) : Nil
  caches = Channel(String).new(jobs)
  jobs.times { |index| caches.send(index.to_s) }
  problems = Driver.map(worlds.all, jobs) do |world|
    cache = caches.receive
    flags = %w(--no-codegen --target wasm32-unknown-wasi -Dwithout_mt -Dawsm_bindgen --error-trace)
    outcome = Driver.run("crystal", ["build", *flags, worlds.guest_program(world)], env: Corpus.environment(work, cache))
    caches.send(cache)
    "#{world} does not compile for guests:\n#{Toolchain.last(outcome.output + outcome.error)}" unless outcome.success?
  end
  worlds.failures.concat(problems.compact)
end

# Links bindings for hosts with components.
def link(worlds : Worlds, tools : Toolchain, work : String, jobs : Int32) : Nil
  errors = Driver.map(worlds.all, jobs) { |world| worlds.make(world, tools) }
  left_out = 0
  worlds.all.zip(errors) do |world, error|
    next unless error
    # It gives types that worlds use names of its own, which are not always allowed together.
    next left_out += 1 if error.includes?("conflicts with previous name `import-type-")
    worlds.failures << "#{world}: wasm-tools cannot make a component: #{error}"
  end
  puts "#{left_out} worlds left out, for which wasm-tools has no component"
  worlds.link(worlds.all.zip(errors).compact_map { |world, error| world unless error }, work, jobs)
end

Driver.locked(File.join(work, "bindings")) do |output|
  start, work = Time.instant, File.realpath(work)
  tools = Toolchain.new(work, output)
  Dir.mkdir_p(File.join(work, "packages"))
  numbers = (seed...seed + count).to_a
  paths = Driver.map(numbers, jobs) { |number| package(number, tools, File.join(work, "packages")) }
  packages = numbers.zip(paths).compact_map { |number, path| {number.to_s, path} if path }.to_h
  worlds = Worlds.new(packages, output, guest: guest)
  puts "#{packages.size} packages with #{worlds.all.size} worlds, #{count - packages.size} contradict themselves (#{start.elapsed.total_seconds.to_i} s)"

  guest ? check(worlds, work, jobs) : link(worlds, tools, work, jobs)
  worlds.check_format
  Driver.report(worlds.failures)
  puts "#{worlds.all.size} worlds from seed #{seed}, #{worlds.failures.size} failures (#{start.elapsed.total_seconds.to_i} s)"
  exit(worlds.failures.empty? && !worlds.all.empty? ? 0 : 1)
end
