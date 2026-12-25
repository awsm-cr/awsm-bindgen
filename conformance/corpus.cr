# The WIT packages that bindings are checked with, by pinned commits.
require "file_utils"
require "awsm-ast/conformance/driver"

# Shows how far a program is, wherever its output goes.
STDOUT.sync = true

module Corpus
  extend self

  SHARD = File.dirname(__DIR__)

  # A commit of a repository, and the directories that are needed.
  record Source, repository : String, commit : String, only : Array(String)

  # v0.64.1
  WIT_BINDGEN = Source.new("bytecodealliance/wit-bindgen", "ca4140d3b8d0c4f981be9eb01f620115446cc0bc", %w(tests/codegen tests/runtime))

  # Submodules of wit-bindgen in tests/codegen.
  SUBMODULES = {
    "wasi-cli"        => "6ae82617096e83e6606047736e84ac397b788631",
    "wasi-clocks"     => "8d875dfb5fbdcc28f450d9003ea87591ee372f4e",
    "wasi-filesystem" => "e79b05803e9ffd3b0cfdc0a8af20ac743abbe36a",
    "wasi-http"       => "a81c61fc584278f801393b22289840a439e51f50",
    "wasi-io"         => "324be895965666805cb1c622ed4f071b9e3cbd65",
  }

  WASI = {
    "wasi-0.2.12" => "281ba75fafcd50961ef55f9e52747afcc9b71ede",
    "wasi-0.3.3"  => "b21c0a17b777e13af68e2a34dd4e3b4ec4523b3e",
  }

  # Fetches everything below *work* that is not there yet. Returns the paths of all
  # packages by name.
  def packages(work : String) : Hash(String, String)
    sources = {"wit-bindgen" => WIT_BINDGEN}
    SUBMODULES.each { |name, commit| sources[name] = Source.new("WebAssembly/#{name}", commit, %w(wit)) }
    WASI.each { |name, commit| sources[name] = Source.new("WebAssembly/WASI", commit, %w(proposals)) }
    fetched = sources.keys.zip(Driver.map(sources, 6) do |(name, source)|
      Driver.checkout(File.join(work, "checkouts", "#{name}-#{source.commit[0, 10]}"), source.repository, source.commit, source.only)
    end).to_h
    cases = {} of String => String
    add_codegen(cases, File.join(fetched["wit-bindgen"], "tests", "codegen"))
    SUBMODULES.each_key { |name| cases["codegen/#{name}"] = File.join(fetched[name], "wit") }
    add_runtime(cases, File.join(fetched["wit-bindgen"], "tests", "runtime"))
    WASI.each_key { |name| add_release(cases, name, File.join(fetched[name], "proposals"), work) }
    cases
  end

  # Files and directories that wit-bindgen tests its code generators with.
  private def add_codegen(cases : Hash(String, String), directory : String) : Nil
    Dir.children(directory).sort!.each do |name|
      path = File.join(directory, name)
      if name.ends_with?(".wit")
        cases["codegen/#{name}"] = path
      elsif Dir.exists?(File.join(path, "wit"))
        cases["codegen/#{name}"] = File.join(path, "wit")
      end
    end
  end

  # Its run-time tests, which have a `test.wit` each.
  private def add_runtime(cases : Hash(String, String), directory : String) : Nil
    Dir.glob(File.join(directory, "**", "test.wit")).map { |path| File.dirname(path) }.sort!.each do |place|
      name = Path[place].relative_to(directory)
      cases["runtime/#{name}"] = Dir.exists?(File.join(place, "deps")) ? place : File.join(place, "test.wit")
    end
  end

  # The proposals of a release of WASI. Each gets a directory with all others in `deps`.
  private def add_release(cases : Hash(String, String), release : String, proposals : String, work : String) : Nil
    names = Dir.children(proposals).select { |name| Dir.exists?(File.join(proposals, name, "wit")) }.sort!
    names.each do |name|
      target = File.join(work, "releases", release, name)
      copy(File.join(proposals, name, "wit"), target)
      names.each { |other| copy(File.join(proposals, other, "wit"), File.join(target, "deps", other)) unless other == name }
      cases["#{release}/#{name}"] = target
    end
  end

  # Copies a package without its own dependencies.
  private def copy(source : String, target : String) : Nil
    Dir.mkdir_p(target)
    Dir.each_child(source) do |name|
      FileUtils.cp_r(File.join(source, name), target) unless name == "deps"
    end
  end

  # The environment in which Crystal finds this shard as `awsm-bindgen`. *cache* is where
  # the compiler keeps what it needs again.
  def environment(work : String, cache : String) : Hash(String, String)
    link = File.join(work, "lib", "awsm-bindgen", "src")
    unless File.symlink?(link)
      Dir.mkdir_p(File.dirname(link))
      File.symlink(File.join(SHARD, "src"), link)
    end
    path = Driver.run!("crystal", ["env", "CRYSTAL_PATH"]).output.strip.split(Process::PATH_DELIMITER)
    path = path.map { |part| part == "lib" ? File.join(SHARD, "lib") : part }
    {"CRYSTAL_PATH" => [File.join(work, "lib"), *path].join(Process::PATH_DELIMITER), "CRYSTAL_CACHE_DIR" => File.join(work, "cache-#{cache}")}
  end
end
