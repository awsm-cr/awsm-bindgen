# Generates bindings for guests from real WIT packages and compiles them.
#
#     crystal run conformance/guest_worlds.cr
#
# The packages are the same as for hosts, see run.cr. For each world:
#
# - awsm-bindgen generates bindings, which `crystal tool format` must agree with.
# - They are compiled to WebAssembly with a program that implements all exports and uses
#   everything else. See guest_driver.cr.
# - `awsm-bindgen build` makes a component, which `wasm-tools` has to find valid. Its
#   exports are those of the world, and its imports those of the world and of WASI, which
#   the standard library of Crystal uses.
#
# Any failure fails the run. Needs git and `wasm-tools`, on PATH or as WASM_TOOLS. All
# inputs are pinned.
require "json"
require "./worlds"

only, part, parts, jobs, work = "", 1, 1, Math.min(6, System.cpu_count.to_i), File.join(__DIR__, ".work")
OptionParser.parse do |options|
  options.banner = "Usage: guest_worlds [options]"
  options.on("--only TEXT", "only packages whose name contains this") { |text| only = text }
  options.on("--part K/N", "only a part of the worlds, such as 2/4") { |text| part, parts = text.split('/').map(&.to_i) }
  options.on("--work DIRECTORY", "where files are kept") { |directory| work = directory }
  options.on("--jobs N", "compilers to run at once") { |number| jobs = number.to_i }
end

# What a component or a world imports and exports.
class Interface
  getter imports = Set(String).new
  getter exports = Set(String).new

  # Reads it from the component *path*, or from the package there if *world* is the full
  # name of one of its worlds.
  def initialize(tools : String, path : String, world : String? = nil)
    @types = JSON.parse(Driver.run!(tools, ["component", "wit", "--json", "--all-features", path], timeout: 1.minute).output)
    found = @types["worlds"].as_a.find { |item| world.nil? || qualified(item) == world } || Driver.fail("#{path} has no world #{world}")
    { {"imports", @imports}, {"exports", @exports} }.each do |side, names|
      found[side].as_h.each { |key, item| names << name(key, item) unless item["type"]? }
    end
  end

  private def name(key : String, item : JSON::Any) : String
    return key unless key.starts_with?("interface-") && (interface = item["interface"]?)
    qualified(@types["interfaces"][interface["id"].as_i])
  end

  # The full name of an interface or world.
  private def qualified(item : JSON::Any) : String
    package, at, version = @types["packages"][item["package"].as_i]["name"].as_s.partition('@')
    "#{package}/#{item["name"]}#{at}#{version}"
  end
end

# Compiles the bindings of a world. Returns what went wrong.
def check(worlds : Worlds, world : World, tools : Toolchain, output : String, slot : String) : String?
  # The next world writes over it.
  component = File.join(output, "#{slot}.wasm")
  error = tools.component(worlds.guest_program(world), component, slot) || tools.invalid?(component)
  return error if error
  actual = Interface.new(tools.wasm_tools, component)
  full_name = File.open(File.join(output, "#{world.module_name}.cr"), &.gets).to_s.split('`')[1]
  expected = Interface.new(tools.wasm_tools, world.path, full_name)
  other = (actual.imports - expected.imports).reject(&.starts_with?("wasi:"))
  return if other.empty? && actual.exports == expected.exports
  "has the imports #{other} and exports #{actual.exports} instead of #{expected.exports}"
end

Driver.locked(File.join(work, "guests#{part}")) do |output|
  start, work = Time.instant, File.realpath(work)
  packages = Corpus.packages(work).select { |name| name.includes?(only) }
  worlds = Worlds.new(packages, output, guest: true)
  puts "#{packages.size} packages with #{worlds.all.size} worlds (#{start.elapsed.total_seconds.to_i} s)"
  worlds.check_format

  tools = Toolchain.new(work, output)
  tools.bindgen
  slots = Channel(String).new(jobs)
  jobs.times { |index| slots.send("guests#{part}-#{index}") }
  chosen = worlds.all.each_slice(parts).compact_map(&.[part - 1]?).to_a
  errors = Driver.map(chosen, jobs) do |world|
    slot = slots.receive
    check(worlds, world, tools, output, slot).tap { slots.send(slot) }
  end
  chosen.zip(errors) { |world, error| worlds.failures << "#{world} #{error}" if error }
  puts "built #{chosen.size} components, #{worlds.failures.size} failures (#{start.elapsed.total_seconds.to_i} s)"
  Driver.report(worlds.failures)
  exit(worlds.failures.empty? && !chosen.empty? ? 0 : 1)
end
