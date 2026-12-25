# Follows the README: compiles the components and the host of its examples with the
# commands there, and runs them.
#
#     crystal run conformance/readme.cr
#
# A block of code after a line that ends with the name of a file and a colon goes into
# that file. Everything but Crystal is fetched.
require "./toolchain"

work = File.join(__DIR__, ".work")
OptionParser.parse do |options|
  options.banner = "Usage: readme [options]"
  options.on("--work DIRECTORY", "where files are kept") { |directory| work = directory }
end

# The only block of code in the text from the first heading to the second.
def block(readme : String, language : String, from : String, to : String) : String
  section = readme[(readme.index(from) || Driver.fail("no #{from}"))...(readme.index(to) || Driver.fail("no #{to}"))]
  blocks = section.scan(/```#{language}\n(.*?)```/m).map(&.[1])
  blocks.size == 1 ? blocks[0] : Driver.fail("#{blocks.size} blocks of #{language} after #{from}")
end

def expect(actual : String, expected : String) : Nil
  puts actual
  Driver.fail("expected #{expected}") unless actual == "#{expected}\n"
end

Driver.locked(File.join(work, "readme")) do |project|
  readme = File.read(File.join(Corpus::SHARD, "README.md"))
  files = readme.scan(/`(\S+)`:\n\n```\w+\n(.*?)```/m).to_h { |match| {match[1], match[2]} }
  Driver.fail("the README has the files #{files.keys}") unless files.keys.sort! == %w(src/host.cr src/lines.cr wit/app.wit)
  # The example of sockets has no name there.
  files["src/hello.cr"] = block(readme, "crystal", "### Sockets, pipes and processes", "### Limits")
  files.each do |name, code|
    path = File.join(project, name)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, code)
  end
  File.copy(File.join(Corpus::SHARD, "README.md"), File.join(project, "README.md"))
  # What other runs left must not hide that something is not built.
  %w(app.wasm hello.wasm src/bindings.cr src/app.cr).each { |name| File.write(File.join(project, name), "") }

  work = File.realpath(work)
  Dir.mkdir_p(File.join(project, "bin"))
  tools = Toolchain.new(work, File.join(project, "bin"))
  tools.bindgen
  environment = Corpus.environment(work, "readme").merge({
    "PATH"               => "#{project}/bin#{Process::PATH_DELIMITER}#{ENV["PATH"]}",
    "AWSM_BINDGEN_TOOLS" => File.join(work, "tools"),
  })
  run = ->(command : String, arguments : Array(String)) { Driver.run!(command, arguments, env: environment, chdir: project).output }

  run.call("sh", ["-exc", block(readme, "bash", "## Components in Crystal", "### What is generated for components")])
  run.call(tools.bindgen, %w(wit -o src/app.cr))
  run.call("crystal", %w(build src/host.cr -o bin/host))
  expect(run.call("bin/host", [] of String), "Awsm::Bindings::Ok(UInt32)(@value=#{readme.count('\n')})")

  run.call(tools.bindgen, %w(build src/hello.cr -o hello.wasm))
  options = readme.match!(/`wasmtime run (-S \S+) app\.wasm`/)[1].split
  expect(run.call(tools.wasmtime, ["run", *options, "hello.wasm"]), "Hello!")
end
