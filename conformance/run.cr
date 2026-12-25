# Generates bindings for real WIT packages, compiles them and links them.
#
#     crystal run conformance/run.cr
#
# The packages are the ones that wit-bindgen tests its code generators with, those of its
# run-time tests, and the interfaces of WASI 0.2 and 0.3. For each world:
#
# - awsm-bindgen generates bindings, which `crystal tool format` must agree with.
# - They are compiled together with code that implements all imports and calls all exports,
#   so that the compiler checks every method. See driver.cr.
# - `wasm-tools` makes a component with the imports and exports of the world. It is
#   instantiated with the bindings, which compares every type.
#
# Any failure fails the run. Needs git and `wasm-tools`, on PATH or as WASM_TOOLS. All
# inputs are pinned.
require "./worlds"

only, jobs, work = "", Math.min(6, System.cpu_count.to_i), File.join(__DIR__, ".work")
OptionParser.parse do |options|
  options.banner = "Usage: run [options]"
  options.on("--only TEXT", "only packages whose name contains this") { |text| only = text }
  options.on("--work DIRECTORY", "where files are kept") { |directory| work = directory }
  options.on("--jobs N", "compilers to run at once") { |number| jobs = number.to_i }
end

Driver.locked(File.join(work, "bindings")) do |output|
  start, work = Time.instant, File.realpath(work)
  packages = Corpus.packages(work).select { |name| name.includes?(only) }
  worlds = Worlds.new(packages, output)
  puts "#{packages.size} packages with #{worlds.all.size} worlds (#{start.elapsed.total_seconds.to_i} s)"

  tools = Toolchain.new(work, output)
  errors = Driver.map(worlds.all, jobs) { |world| worlds.make(world, tools) }
  worlds.all.zip(errors) { |world, error| worlds.failures << "#{world}: wasm-tools cannot make a component: #{error}" if error }
  puts "made components (#{start.elapsed.total_seconds.to_i} s)"

  worlds.link(worlds.all, work, jobs)
  worlds.check_format
  puts "compiled, linked and instantiated, #{worlds.failures.size} failures (#{start.elapsed.total_seconds.to_i} s)"
  Driver.report(worlds.failures)
  exit(worlds.failures.empty? && !worlds.all.empty? ? 0 : 1)
end
