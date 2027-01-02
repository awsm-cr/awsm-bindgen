module Awsm::Bindgen
  # :nodoc:
  # A function with the names that it has in Crystal.
  class Signature
    # The underlying WIT function definition.
    getter function : WIT::Function

    # The allocated Crystal method name.
    getter name : String

    # Names and types of the parameters without `self`.
    getter params : Array({String, WIT::Type})

    # Allocates a Crystal method name and parameter names for *function*.
    #
    # *methods* tracks names already taken by other functions in the same scope,
    # and *variables* lists identifiers that parameter names must avoid.
    def initialize(@function : WIT::Function, methods : Names, variables : Enumerable(String) = [] of String)
      @name = methods.allocate(Signature.base_name(@function))
      # Methods pass the handle of their object on, which is a method as well.
      names = Names.new(Names::KEYWORDS + ["handle"] + variables.to_a)
      params = @function.kind.method? ? @function.params[1..] : @function.params
      @params = params.map { |param| {names.allocate(Names.method(param.name)), param.type} }
    end

    # Constructors and static functions have the resource in their name, since
    # they are not methods of an object.
    protected def self.base_name(function : WIT::Function) : String
      resource = function.resource.try { |resource| Names.method(resource.name) }
      label = function.label.try { |label| Names.method(label) }
      label = "set_#{label}" if function.accessor.set?
      case function.kind
      in .freestanding?, .method? then label.not_nil!
      in .constructor?            then "new_#{resource}"
      in .static?                 then "#{resource}_#{label}"
      end
    end

    # Returns the Crystal method header using *types* to format parameter and
    # return types.
    #
    # *first* prepends an extra parameter before the WIT parameters, and *receiver*
    # prefixes the method name (for example, `"self."`).
    def header(types : Types, first : String? = nil, receiver : String = "") : String
      params = @params.map { |name, type| "#{name} : #{types.crystal(type)}" }
      params.unshift(first) if first
      list = "(#{params.join(", ")})" unless params.empty?
      "def #{receiver}#{@name}#{list} : #{types.crystal(@function.result)}"
    end
  end
end
