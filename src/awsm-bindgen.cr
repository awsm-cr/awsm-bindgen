require "awsm-wit"
require "./awsm/bindgen/error"
require "./awsm/bindgen/options"
require "./awsm/bindgen/naming"
require "./awsm/bindgen/value"
require "./awsm/bindgen/type_mapper"
require "./awsm/bindgen/generator"
require "./awsm/bindgen/cli"

# Root namespace for the `awsm` pure-Crystal WebAssembly toolkit.
module Awsm
end

# Pure-Crystal WebAssembly Interface Types (WIT) to Crystal strongly-typed
# bindings generator built on [`awsm-wit`](https://github.com/awsm-cr/awsm-wit).
#
# ## Example
#
# ```
# wit = <<-WIT
#   package example:greeter@0.1.0;
#
#   interface greet {
#     record person {
#       name: string,
#       age: u32,
#     }
#     hello: func(p: person) -> string;
#   }
# WIT
#
# code = Awsm::Bindgen.generate(wit)
# ```
module Awsm::Bindgen
  # Semantic version of the `awsm-bindgen` shard.
  VERSION = "0.1.0"

  # Parses `wit_source` using `awsm-wit` and returns the resulting
  # `Awsm::Component::WIT::AST::Document`.
  #
  # Raises `Awsm::Component::WIT::ParseError` on invalid WIT syntax.
  #
  # ```
  # doc = Awsm::Bindgen.parse("interface demo { ping: func() -> string; }")
  # doc.items.size # => 1
  # ```
  def self.parse(wit_source : String) : Awsm::Component::WIT::AST::Document
    tokens = Awsm::Component::WIT::Lexer.new(wit_source).tokenize
    Awsm::Component::WIT::Parser.new(tokens).parse
  end

  # Parses `wit_source` and generates strongly-typed Crystal bindings as a
  # single source `String`.
  #
  # ```
  # code = Awsm::Bindgen.generate(
  #   "interface calc { add: func(a: s32, b: s32) -> s32; }",
  #   Awsm::Bindgen::Options.new(module_name: "CalcBindings")
  # )
  # ```
  def self.generate(wit_source : String, options : Options = Options.new) : String
    generate(parse(wit_source), options)
  end

  # Generates strongly-typed Crystal bindings from a pre-parsed
  # `Awsm::Component::WIT::AST::Document` as a single source `String`.
  #
  # ```
  # doc = Awsm::Bindgen.parse("interface calc { add: func(a: s32, b: s32) -> s32; }")
  # code = Awsm::Bindgen.generate(doc)
  # ```
  def self.generate(document : Awsm::Component::WIT::AST::Document, options : Options = Options.new) : String
    Generator.new(options).generate(document)
  end

  # Parses `wit_source` and returns a `Hash(String, String)` mapping relative
  # `.cr` filenames to their generated Crystal source code.
  #
  # ```
  # files = Awsm::Bindgen.generate_files("interface greet { hi: func(); }")
  # files.keys # => ["greet.cr"]
  # ```
  def self.generate_files(wit_source : String, options : Options = Options.new) : Hash(String, String)
    generate_files(parse(wit_source), options)
  end

  # Generates a `Hash(String, String)` mapping relative `.cr` filenames to
  # their generated Crystal source code from `document`.
  #
  # ```
  # doc = Awsm::Bindgen.parse("interface greet { hi: func(); }")
  # files = Awsm::Bindgen.generate_files(doc)
  # files.keys # => ["greet.cr"]
  # ```
  def self.generate_files(document : Awsm::Component::WIT::AST::Document, options : Options = Options.new) : Hash(String, String)
    Generator.new(options).generate_files(document)
  end

  # Parses `wit_source`, writes one `.cr` file per interface/world into
  # `output_dir` (creating the directory if needed), and returns the array of
  # written file paths.
  #
  # ```
  # paths = Awsm::Bindgen.generate_files("interface greet { hi: func(); }", "/tmp/out")
  # ```
  def self.generate_files(wit_source : String, output_dir : String, options : Options = Options.new) : Array(String)
    generate_files(parse(wit_source), output_dir, options)
  end

  # Writes generated `.cr` files for `document` into `output_dir` (creating the
  # directory if needed) and returns the array of written file paths.
  #
  # ```
  # doc = Awsm::Bindgen.parse("interface greet { hi: func(); }")
  # paths = Awsm::Bindgen.generate_files(doc, "/tmp/out")
  # ```
  def self.generate_files(document : Awsm::Component::WIT::AST::Document, output_dir : String, options : Options = Options.new) : Array(String)
    files = generate_files(document, options)
    Dir.mkdir_p(output_dir)
    written = [] of String
    files.each do |relative_path, content|
      full_path = File.join(output_dir, relative_path)
      File.write(full_path, content)
      written << full_path
    end
    written
  end
end
