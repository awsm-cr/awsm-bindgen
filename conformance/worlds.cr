# Generates bindings for many worlds and puts all of the generated code to use.
require "../src/awsm-bindgen"
require "./toolchain"

# A world of a package, and the module that is generated for it.
record World, package : String, path : String, name : String, module_name : String do
  def to_s(io : IO) : Nil
    io << package << ' ' << name << " (" << module_name << ')'
  end
end

# Bindings for the worlds of some packages, which are given by name and path.
class Worlds
  getter all = [] of World

  # What went wrong.
  getter failures = [] of String

  # Writes them to `output`, for guests or else for hosts.
  def initialize(packages : Hash(String, String), @output : String, *, guest : Bool = false)
    packages.each do |name, path|
      Awsm::Component::WIT.load(path, features: nil).root.worlds.each_value do |world|
        module_name = "World#{@all.size + 1}"
        File.write(file(module_name), Awsm::Bindgen.generate(world, module_name, guest: guest))
        @all << World.new(name, path, world.name, module_name)
      end
    rescue error
      @failures << "#{name}: #{error.message.to_s.gsub(/\s+/, " ")}"
    end
  end

  # Reports it if the formatter would change generated code.
  def check_format : Nil
    return if @all.empty?
    outcome = Driver.run("crystal", ["tool", "format", "--check"] + @all.map { |world| file(world.module_name) })
    @failures << "`crystal tool format` changes generated code:\n#{Toolchain.last(outcome.error)}" unless outcome.success?
  end

  # Links the bindings of some of the worlds for hosts with components, *jobs* compilers at
  # a time. The worlds are those for which `make` could make one.
  def link(worlds : Array(World), work : String, jobs : Int32) : Nil
    batches = (0...jobs).map { |index| worlds.each_slice(jobs).compact_map(&.[index]?).to_a }.reject(&.empty?)
    problems = Driver.map(batches.each_with_index, jobs) { |(some, index)| link_batch(some, index, work) }
    @failures.concat(problems.compact)
  end

  # Compiles and runs one program for all of these.
  private def link_batch(worlds : Array(World), index : Int32, work : String) : String?
    source = File.join(@output, "batch#{index}.cr")
    File.open(source, "w") do |io|
      io.puts %(require "#{Path[__DIR__].relative_to(@output)}/driver")
      worlds.each { |world| io.puts %(require "./#{world.module_name}") }
      worlds.each { |world| io.puts %(drive(#{world.module_name}, "#{world.package} #{world.name}", "#{component(world)}")) }
    end
    program = File.join(@output, "batch#{index}")
    built = Driver.run("crystal", ["build", "--error-trace", source, "-o", program], env: Corpus.environment(work, index.to_s))
    return "batch #{index} does not compile:\n#{Toolchain.last(built.output)}#{Toolchain.last(built.error)}" unless built.success?
    ran = Driver.run(program, timeout: 5.minutes)
    "#{ran.output}#{ran.error}(#{ran.ending})" unless ran.success?
  end

  # Makes a component with the imports and exports of a world by means of `wasm-tools`.
  # Returns what it says if it cannot.
  def make(world : World, tools : Toolchain) : String?
    embedded = "#{component(world)}.embedded"
    { {"embed", "--dummy", "--all-features", "-w", "%#{world.name}", world.path, "-o", embedded}, {"new", embedded, "-o", component(world)} }.each do |arguments|
      outcome = Driver.run(tools.wasm_tools, ["component", *arguments])
      return outcome.error.split.join(' ').presence || outcome.ending unless outcome.success?
    end
  end

  def component(world : World) : String
    File.join(@output, "#{world.module_name}.wasm")
  end

  # The source of a program that uses the bindings of a world for guests. Returns its path.
  def guest_program(world : World) : String
    source = file("use_#{world.module_name}")
    File.write(source, <<-CRYSTAL)
      require "./#{world.module_name}"
      require "#{Path[__DIR__].relative_to(@output)}/guest_driver"
      drive(#{world.module_name})

      CRYSTAL
    source
  end

  private def file(name : String) : String
    File.join(@output, "#{name}.cr")
  end
end
