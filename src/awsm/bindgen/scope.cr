module Awsm::Bindgen
  # :nodoc:
  # A module or type of the generated code, which knows its constants. That
  # makes it possible to refer to others by names that are short, but not
  # shadowed.
  class Scope
    # The Crystal constant name (or root module path) of this scope.
    getter name : String

    # The enclosing scope, or `nil` for the root scope.
    getter parent : Scope?

    # Creates a scope with *name*, optional *parent*, and *reserved* constant names.
    # *name* may be a qualified path (such as `"App::Plugin"`) when *parent* is `nil`.
    def initialize(@name : String, @parent : Scope? = nil, reserved : Enumerable(String) = [] of String)
      @names = Names.new(reserved)
    end

    # Introduces a constant for a WIT name.
    def constant(name : String) : String
      @names.allocate(Names.constant(name))
    end

    # Introduces a module or type for a WIT name, and a version if there are
    # several with the same name.
    def nested(name : String, reserved : Enumerable(String) = [] of String, version : String? = nil) : Scope
      name = Names.constant(name)
      name += "V#{version.gsub(/[^0-9A-Za-z]+/, "_")}" if version
      Scope.new(@names.allocate(name), self, reserved)
    end

    # A module or type with a name that was reserved for it.
    def reserved(name : String, reserved : Enumerable(String) = [] of String) : Scope
      raise ArgumentError.new("#{name} is not reserved") unless @names.taken?(name)
      Scope.new(name, self, reserved)
    end

    # The scope itself and those around it, innermost first.
    def chain : Array(Scope)
      chain = [self]
      while parent = chain.last.parent
        chain << parent
      end
      chain
    end

    # How to refer to a constant of another scope from within this one.
    def reference(owner : Scope, name : String) : String
      path = name
      owner.chain.each do |scope|
        return path if resolve(path.partition("::").first).same?(scope)
        path = "#{scope.name}::#{path}"
      end
      resolve(path.partition("::").first) ? "::#{path}" : path
    end

    # How to refer to another scope from within this one.
    def reference(scope : Scope) : String
      parent = scope.parent || return external(scope.name)
      reference(parent, scope.name)
    end

    # How to refer to a constant that was not generated.
    def external(path : String) : String
      resolve(path.partition("::").first) ? "::#{path}" : path
    end

    # The scope in which Crystal finds the constant.
    private def resolve(name : String) : Scope?
      chain.find(&.defines?(name))
    end

    # Returns `true` if this scope defines or reserves a constant named *name*.
    protected def defines?(name : String) : Bool
      @names.taken?(name)
    end
  end
end
