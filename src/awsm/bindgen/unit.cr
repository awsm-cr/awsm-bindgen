module Awsm::Bindgen
  # Shorthand for `Component::WIT`.
  private alias WIT = Component::WIT

  # :nodoc:
  # What is generated from one interface, as imported or as exported, or from the
  # items of the world itself. An interface that a world both imports and exports
  # makes two units, since components do not treat their types as the same.
  class Unit
    # The name by which components import or export the interface; nil for the
    # items of the world.
    getter key : String?

    # The underlying WIT interface or world.
    getter item : WIT::Interface | WIT::World

    # The Crystal module scope allocated for this unit.
    getter scope : Scope

    # Whether this unit represents an exported interface.
    getter? exported : Bool

    # Whether something else than the bindings provides the interface.
    getter? external : Bool

    # Named WIT types defined or imported in this unit.
    getter types : Hash(String, WIT::TypeDef)

    # Functions belonging to this unit.
    getter functions : Array(WIT::Function)

    @scopes = {} of WIT::TypeDef => Scope

    # Creates a unit for *item* in *scope* with its *types*, *functions*, and
    # optional import/export *key*, allocating nested scopes for each type.
    def initialize(@key : String?, @item : WIT::Interface | WIT::World, @scope : Scope,
                   @types : Hash(String, WIT::TypeDef), @functions : Array(WIT::Function), @exported : Bool = false, @external : Bool = false)
      @types.each_value { |type| @scopes[type] = @scope.nested(type.name, reserved(type)) }
    end

    # Constants that a type has in any case.
    private def reserved(type : WIT::TypeDef) : Enumerable(String)
      case type.definition
      when WIT::RecordType                  then {"FIELDS"}
      when WIT::ResourceType                then {"TYPE"}
      when WIT::VariantType, WIT::UnionType then {"Kind"}
      when WIT::EnumType                    then {"As", "Nil", "IsA", "RespondsTo"}
      when WIT::FlagsType                   then {"As", "Nil", "IsA", "RespondsTo", "None", "All"}
      else                                       [] of String
      end
    end

    # The scope that a type of this unit makes.
    def scope(type : WIT::TypeDef) : Scope
      @scopes[type]
    end

    # The resources that the unit introduces.
    def resources : Array(WIT::TypeDef)
      @types.values.select(&.definition.is_a?(WIT::ResourceType))
    end

    # Other names for resources of other units.
    def resource_aliases : Array(WIT::TypeDef)
      @types.values.select { |type| type.resource? && type.definition.is_a?(WIT::TypeDef) }
    end

    # The functions that belong to a resource and need an object of it.
    def methods(resource : WIT::TypeDef) : Array(WIT::Function)
      @functions.select { |function| function.kind.method? && function.resource == resource }
    end

    # The functions that do not need an object: free and static functions, and
    # constructors.
    def free_functions : Array(WIT::Function)
      @functions.reject(&.kind.method?)
    end
  end
end
