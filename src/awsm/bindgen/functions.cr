module Awsm::Bindgen
  # :nodoc:
  # A function with the names that it has in Crystal.
  class Signature
    getter function : WIT::Function
    getter name : String

    # Names and types of the parameters without `self`.
    getter params : Array({String, WIT::Type})

    # `methods` are the names taken by other functions in the same place, and
    # `variables` those that parameters must not have.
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

    # The method header. `first` is a parameter in front of the others, and
    # `receiver` what the method is defined on, such as `self.`.
    def header(types : Types, first : String? = nil, receiver : String = "") : String
      params = @params.map { |name, type| "#{name} : #{types.crystal(type)}" }
      params.unshift(first) if first
      list = "(#{params.join(", ")})" unless params.empty?
      "def #{receiver}#{@name}#{list} : #{types.crystal(@function.result)}"
    end
  end
end
