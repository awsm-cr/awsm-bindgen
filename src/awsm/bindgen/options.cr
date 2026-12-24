module Awsm::Bindgen
  # Configuration options controlling Crystal code generation from WIT definitions.
  #
  # ```
  # options = Awsm::Bindgen::Options.new(
  #   module_name: "MyApp::Bindings",
  #   world: "greeter",
  #   generate_host: true,
  #   generate_guest: true,
  #   include_docs: true,
  # )
  # ```
  struct Options
    # Optional root Crystal module namespace wrapping all generated bindings
    # (for example `"MyApp::Wasi"`). When `nil`, the WIT package declaration is
    # used if present, or bindings are emitted at the top level.
    property module_name : String?

    # Optional target WIT world name to generate bindings for.
    # When `nil`, bindings are generated for all interfaces and worlds in the document.
    property world : String?

    # Whether to emit host-side abstract modules and linker/registry dispatch
    # helpers for imported functions and interfaces.
    property? generate_host : Bool

    # Whether to emit strongly-typed guest wrapper classes for exported
    # functions and interfaces.
    property? generate_guest : Bool

    # Whether to emit Crystal doc comments derived from WIT comments and signatures.
    property? include_docs : Bool

    # Creates a new `Options` instance with the given code generation settings.
    #
    # ```
    # opts = Awsm::Bindgen::Options.new(module_name: "Demo", generate_host: false)
    # opts.generate_host?  # => false
    # opts.generate_guest? # => true
    # ```
    def initialize(
      @module_name : String? = nil,
      @world : String? = nil,
      @generate_host : Bool = true,
      @generate_guest : Bool = true,
      @include_docs : Bool = true,
    )
    end
  end
end
