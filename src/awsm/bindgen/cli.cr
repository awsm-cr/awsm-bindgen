require "option_parser"
require "./error"
require "./options"

module Awsm::Bindgen
  # Command-line interface for generating Crystal bindings from `.wit` files.
  #
  # ```
  # exit_code = Awsm::Bindgen::CLI.run(["--help"])
  # exit_code # => 0
  # ```
  module CLI
    # Runs the `awsm-bindgen` CLI with the given `args`, writing output to
    # `stdout` and errors to `stderr`. Returns `0` on success or a non-zero
    # exit status on error.
    #
    # Supported flags:
    # - `--world NAME` / `-w NAME`: Target WIT world name
    # - `--module NAME` / `-m NAME`: Root Crystal module namespace
    # - `--output PATH` / `-o PATH`: Output file path (or directory with `--multi-file`)
    # - `--multi-file`: Emit one Crystal file per interface/world into `--output`
    # - `--host-only`: Generate host bindings only
    # - `--guest-only`: Generate guest bindings only
    # - `--no-docs`: Omit generated Crystal doc comments
    # - `--version` / `-v`: Print version and exit
    # - `--help` / `-h`: Print usage information and exit
    #
    # ```
    # stdout = IO::Memory.new
    # stderr = IO::Memory.new
    # code = Awsm::Bindgen::CLI.run(["--version"], stdout: stdout, stderr: stderr)
    # code # => 0
    # ```
    def self.run(
      args : Array(String),
      stdout : IO = STDOUT,
      stderr : IO = STDERR,
    ) : Int32
      options = Options.new
      output_path : String? = nil
      multi_file = false
      show_help = false
      show_version = false
      input_files = [] of String

      parser = OptionParser.new do |p|
        p.banner = "Usage: awsm-bindgen [options] <file.wit>"

        p.on("-w NAME", "--world=NAME", "Target WIT world name") do |w|
          options.world = w
        end

        p.on("-m NAME", "--module=NAME", "Root Crystal module namespace") do |m|
          options.module_name = m
        end

        p.on("-o PATH", "--output=PATH", "Output file path (or directory with --multi-file)") do |o|
          output_path = o
        end

        p.on("--multi-file", "Generate separate files per interface/world into --output directory") do
          multi_file = true
        end

        p.on("--host-only", "Generate host-side bindings only") do
          options.generate_host = true
          options.generate_guest = false
        end

        p.on("--guest-only", "Generate guest-side bindings only") do
          options.generate_host = false
          options.generate_guest = true
        end

        p.on("--no-docs", "Omit generated Crystal doc comments") do
          options.include_docs = false
        end

        p.on("-v", "--version", "Show version") do
          show_version = true
        end

        p.on("-h", "--help", "Show this help message") do
          show_help = true
        end

        p.unknown_args do |remaining|
          input_files.concat(remaining)
        end
      end

      begin
        parser.parse(args)
      rescue ex : OptionParser::Exception
        stderr.puts "Error: #{ex.message}"
        stderr.puts parser
        return 1
      end

      if show_help
        stdout.puts parser
        return 0
      end

      if show_version
        stdout.puts "awsm-bindgen #{VERSION}"
        return 0
      end

      if input_files.empty?
        stderr.puts "Error: missing input WIT file"
        stderr.puts parser
        return 1
      end

      input_path = input_files.first
      unless File.exists?(input_path)
        stderr.puts "Error: file not found: #{input_path}"
        return 1
      end

      begin
        wit_source = File.read(input_path)
        if multi_file
          dir = output_path
          target_dir = dir ? dir : "."
          written = Awsm::Bindgen.generate_files(wit_source, target_dir, options)
          written.each { |path| stdout.puts "Generated #{path}" }
        else
          code = Awsm::Bindgen.generate(wit_source, options)
          if out_path = output_path
            parent = File.dirname(out_path)
            Dir.mkdir_p(parent) unless parent == "."
            File.write(out_path, code)
          else
            stdout.print code
          end
        end
        0
      rescue ex : Awsm::Bindgen::Error | Awsm::Component::WIT::ParseError
        stderr.puts "Error: #{ex.message}"
        1
      end
    end
  end
end
