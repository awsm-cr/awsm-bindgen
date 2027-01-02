require "option_parser"
require "../../awsm-bindgen"

module Awsm::Bindgen
  # :nodoc:
  # The `awsm-bindgen` command.
  module CLI
    # Parses *args*, loads the target WIT package or component, writes generated
    # bindings to the configured output file or *stdout*, and returns the process
    # exit status.
    #
    # Help output is written to *stdout* and errors are reported to *stderr*.
    def self.run(args : Array(String), stdout : IO = STDOUT, stderr : IO = STDERR) : Int32
      world = module_name = output = nil
      features = [] of String
      dependencies = [] of String
      external = [] of String
      paths = [] of String
      done = guest = false
      parser = OptionParser.new do |parser|
        parser.banner = <<-TEXT
          Usage: awsm-bindgen [options] PATH

          Generates Crystal bindings for a WIT world: for programs that run components,
          or for components that are written in Crystal. PATH is a WIT file, a directory
          with WIT files, or a component.

          TEXT
        parser.on("-w WORLD", "--world=WORLD", "The world, unless there is only one") { |value| world = value }
        parser.on("-g", "--guest", "Generate bindings for a component, instead of a host") { guest = true }
        parser.on("-m NAME", "--module=NAME", "The Crystal module, instead of one named after the world") { |value| module_name = value }
        parser.on("-o FILE", "--output=FILE", "Write to the file instead of standard output") { |value| output = value }
        parser.on("-d PATH", "--dependency=PATH", "Another WIT package that PATH refers to") { |value| dependencies << value }
        parser.on("--external=NAMES", "What something else provides to the linker of the host: interfaces, packages or namespaces, such as wasi") { |value| external.concat(value.split(',', remove_empty: true)) }
        parser.on("--features=NAMES", "Include definitions that are @unstable") { |value| features.concat(value.split(',', remove_empty: true)) }
        parser.on("-h", "--help", "Print this help") do
          stdout.puts parser
          done = true
        end
        parser.unknown_args { |before, after| paths = before + after }
      end
      parser.parse(args)
      return 0 if done
      return fail(stderr, "expected one path, see --help") unless paths.size == 1

      resolution = Component::WIT.load(paths[0], dependencies, features)
      bindings = Bindgen.generate(resolution.world(world), module_name, guest: guest, external: external)
      if path = output
        File.write(path, bindings)
      else
        stdout << bindings
      end
      0
    rescue error : OptionParser::Exception | Error::Base | ArgumentError | File::Error
      fail(stderr, error.message)
    end

    # Sanitizes *message* against terminal control sequences, prints it to *stderr*,
    # and returns a non-zero exit status (`1`).
    private def self.fail(stderr : IO, message : String?) : Int32
      # Messages quote files, which could contain sequences that control a terminal.
      printable = message.to_s.scrub.gsub { |char| char.printable? || char.in?('\n', '\t') ? char : char.unicode_escape }
      stderr.puts "awsm-bindgen: #{printable}"
      1
    end
  end
end
