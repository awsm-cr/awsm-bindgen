module Awsm::Bindgen
  # :nodoc:
  # The core functions that generated code imports from one module, which are
  # declared in a `lib`.
  #
  # The linker knows functions by the name that they are imported by, whatever
  # module that is from. So the names get the module as prefix, which is removed
  # when a component is made.
  class Library
    # The scope with the `lib`, and its name there.
    getter scope : Scope
    getter name : String

    @functions = {} of String => {String, String}

    def initialize(@scope : Scope, @name : String, @module_name : String)
    end

    # Adds a function unless it is there. Returns how to call it from a scope.
    def function(name : String, type : ::Awsm::Types::FuncType, from : Scope) : String
      own, _ = @functions[name] ||= {"f#{@functions.size}", Library.signature(type, @scope)}
      "#{from.reference(@scope, @name)}.#{own}"
    end

    # The parameters and the result of a core function in a declaration, which is
    # in the scope unless it is outside of all.
    def self.signature(type : ::Awsm::Types::FuncType, scope : Scope? = nil) : String
      name = ->(value : ::Awsm::Types::ValueType) { scope ? scope.external(crystal(value)) : crystal(value) }
      params = type.params.map_with_index { |param, i| "p#{i} : #{name.call(param)}" }
      list = "(#{params.join(", ")})" unless params.empty?
      "#{list}#{type.results.first?.try { |result| " : #{name.call(result)}" }}"
    end

    # The Crystal type of a core value.
    def self.crystal(type : ::Awsm::Types::ValueType) : String
      case type
      when .i32? then "Int32"
      when .i64? then "Int64"
      when .f32? then "Float32"
      else            "Float64"
      end
    end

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
