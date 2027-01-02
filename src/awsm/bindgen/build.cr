require "option_parser"
require "../../awsm-bindgen"
require "awsm-opt"
require "./build/procs"
require "./build/llvm_ir"
require "./build/tools"
require "./build/interruption"
require "./build/builder"

module Awsm::Bindgen
  # :nodoc:
  # The `awsm-bindgen build` command.
  module BuildCLI
    # Parses *args*, compiles the specified Crystal program to a WebAssembly
    # component (or core module with `--core`), and returns the process exit status.
    #
    # Help output is written to *stdout*, and build logs or error messages are
    # written to *stderr*.
    def self.run(args : Array(String), stdout : IO = STDOUT, stderr : IO = STDERR) : Int32
      options = Builder::Options.new
      done = false
      parser = OptionParser.new do |parser|
        parser.banner = <<-TEXT
          Usage: awsm-bindgen build [options] SOURCE...

          Compiles a Crystal program to a WebAssembly component. With bindings for a
          world, the component has its imports and exports. Otherwise it is a program to
          run, such as with `awsm run`. What this needs besides Crystal is downloaded once.

          TEXT
        parser.on("-o FILE", "--output=FILE", "Where to write the component") { |value| options.output = value }
        parser.on("-r", "--release", "Optimize") { options.release = true }
        parser.on("-D FLAG", "--define=FLAG", "Define a compile-time flag") { |value| options.compiler_flags << "-D#{value}" }
        parser.on("--error-trace", "Show the full trace of compile-time errors") { options.compiler_flags << "--error-trace" }
        parser.on("--link-flags=FLAGS", "More arguments for the linker, such as for libraries") { |value| options.link_flags.concat(Process.parse_arguments(value)) }
        parser.on("--core", "Write the core module instead of a component") { options.core = true }
        parser.on("-h", "--help", "Print this help") do
          stdout.puts parser
          done = true
        end
        parser.unknown_args { |before, after| options.sources = before + after }
      end
      parser.parse(args)
      return 0 if done
      Builder.new(options, Tools.new(log: stderr), stderr).build
      0
    rescue error : OptionParser::Exception | Error::Base | BuildError | ArgumentError | File::Error
      stderr.puts "awsm-bindgen: #{error.message}"
      1
    end
  end
end
