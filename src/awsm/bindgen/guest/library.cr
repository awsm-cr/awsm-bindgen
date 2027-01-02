module Awsm::Bindgen
  # :nodoc:
  # The core functions that generated code imports from one module, which are
  # declared in a `lib`.
  #
  # The linker knows functions by the name that they are imported by, whatever
  # module that is from. So the names get the module as prefix, which is removed
  # when a component is made.
  class Library
    # Scope in which the `lib` is declared.
    getter scope : Scope
    # Constant name of the `lib` within `#scope`.
    getter name : String

    @functions = {} of String => {String, String}

    # Creates an import `lib` builder named *name* inside *scope* for WebAssembly
    # import module *module_name*.
    def initialize(@scope : Scope, @name : String, @module_name : String)
    end

    # Registers an imported function *name* with core signature *type* if not
    # already present, and returns the expression to call it from *from*.
    def function(name : String, type : ::Awsm::Types::FuncType, from : Scope) : String
      own, _ = @functions[name] ||= {"f#{@functions.size}", Library.signature(type, @scope)}
      "#{from.reference(@scope, @name)}.#{own}"
    end

    # Formats the parameter list and optional return type for core function
    # signature *type*, qualifying Crystal types for *scope* when provided.
    def self.signature(type : ::Awsm::Types::FuncType, scope : Scope? = nil) : String
      name = ->(value : ::Awsm::Types::ValueType) { scope ? scope.external(crystal(value)) : crystal(value) }
      params = type.params.map_with_index { |param, i| "p#{i} : #{name.call(param)}" }
      list = "(#{params.join(", ")})" unless params.empty?
      "#{list}#{type.results.first?.try { |result| " : #{name.call(result)}" }}"
    end

    # Returns the Crystal primitive type name for core WebAssembly value *type*.
    def self.crystal(type : ::Awsm::Types::ValueType) : String
      case type
      when .i32? then "Int32"
      when .i64? then "Int64"
      when .f32? then "Float32"
      else            "Float64"
      end
    end

    # Emits the `@[Link]`-annotated `lib` declaration into *output* if any
    # functions were registered.
    def write(output : Output) : Nil
      return if @functions.empty?
      output.line("# :nodoc:")
      output.line("@[#{@scope.external("Link")}(wasm_import_module: #{@module_name.inspect})]")
      output.definition("lib #{@name}") do
        @functions.each { |name, (own, signature)| output.line("fun #{own} = #{"#{@module_name}!#{name}".inspect}#{signature}") }
      end
    end
  end
end
