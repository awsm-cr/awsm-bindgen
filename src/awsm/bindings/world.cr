module Awsm::Bindings
  # :nodoc:
  # The type of a world, against which hosts and components are checked.
  class World
    # Alias for component type definitions.
    private alias Types = Component::Types

    # `encoded` is the Base64 form of the world as WIT is encoded in components.
    # `resources` are the host's implementations of imported resources, by
    # interface and name; the interface is nil for those of the world itself.
    # `external` has imported resources that others put into the linker.
    def initialize(encoded : String, resources : Hash({String?, String}, Component::HostResourceType), @external = [] of {String, String})
      package = Component.load(Base64.decode(encoded)).type
      world = package.exports.first_value.as(Types::TypeEntity).type.as(Types::ComponentType)
      @type = world.exports.first_value.as(Types::ComponentType)
      @resources = {} of Types::ResourceType => Types::ResourceType
      resources.each { |(interface, name), resource| @resources[imported_resource(interface, name)] = resource }
      @substitution = Types::Substitution.new { |resource| @resources[resource]? || resource }
    end

    # The type of an imported function, in terms of the host's resources.
    def import(interface : String?, name : String) : Types::FuncType
      find(interface, name).as(Types::FuncType).substitute(@substitution)
    end

    # The same with the external resources that are in the linker.
    def import(interface : String?, name : String, linker : Component::Linker) : Types::FuncType
      resources = @external.to_h { |(owner, resource)| {imported_resource(owner, resource), external(linker, owner, resource)} }
      import(interface, name).substitute(Types::Substitution.new { |resource| resources[resource]? || resource })
    end

    # The type that the linker has for an external resource.
    def external(linker : Component::Linker, interface : String, name : String) : Types::ResourceType
      item = case found = linker.find(interface)
             when Component::Linker::Interface then found.items[name]?
             when Component::Instance          then found.exports[name]?
             end
      item.as?(Types::ResourceType) || raise Component::LinkError.new("`#{interface}` with the resource `#{name}` has to be in the linker before what uses it")
    end

    # Instantiates a component and checks that it exports what the world does.
    # Raises `Awsm::Component::LinkError` if it does not.
    def instantiate(store : Component::Store, linker : Component::Linker, component : Component::CompiledComponent) : Component::Instance
      check_exports(component.type)
      linker.instantiate(store, component)
    end

    # Whether a component exports the interface. Raises `Awsm::Component::LinkError`
    # if it does, but not as the world says.
    def exported?(component : Component::CompiledComponent, name : String) : Bool
      actual = component.type
      export = find(actual.exports, name) || return false
      check(import_subtyping(actual), "export `#{name}`", export, essential(@type.exports[name]))
      true
    end

    # Looks up an imported entity by *interface* (or nil for world-level) and *name*.
    private def find(interface : String?, name : String) : Types::Entity
      return @type.imports[name] unless interface
      @type.imports[interface].as(Types::InstanceType).exports[name]
    end

    # Looks up an imported resource type by *interface* and *name*.
    private def imported_resource(interface : String?, name : String) : Types::ResourceType
      find(interface, name).as(Types::TypeEntity).type.as(Types::ResourceType)
    end

    # Exports may refer to imported resources, so these come first.
    private def check_exports(actual : Types::ComponentType) : Nil
      subtyping = import_subtyping(actual)
      @type.exports.each do |name, expected|
        export = find(actual.exports, name) || raise Component::LinkError.new("the component does not export `#{name}`")
        check(subtyping, "export `#{name}`", export, essential(expected))
      end
    end

    # Builds a `Component::Subtyping` checker populated with the world's imported resources.
    private def import_subtyping(actual : Types::ComponentType) : Component::Subtyping
      subtyping = Component::Subtyping.new(@type.imported_resources + @type.defined_resources)
      @type.imports.each do |name, expected|
        import = find(actual.imports, name)
        check(subtyping, "import `#{name}`", import, resources(expected, import)) if import
      end
      subtyping
    end

    # Validates that *actual* is a subtype of *expected*, wrapping validation errors as `LinkError`.
    private def check(subtyping : Component::Subtyping, what : String, actual : Types::Entity, expected : Types::Entity) : Nil
      subtyping.check(actual, expected)
    rescue error : Error::ValidationError
      raise Component::LinkError.new("#{what}: #{error.message}")
    end

    # The part of an import that says which resources it has. The linker checks the
    # rest, and components leave out what they do not use.
    private def resources(expected : Types::Entity, actual : Types::Entity) : Types::Entity
      return expected unless expected.is_a?(Types::InstanceType) && actual.is_a?(Types::InstanceType)
      Types::InstanceType.new(expected.exports.select { |name, item| resource?(item) && actual.exports.has_key?(name) })
    end

    # An export without the names of value types, which components may lack.
    private def essential(entity : Types::Entity) : Types::Entity
      return entity unless entity.is_a?(Types::InstanceType)
      exports = entity.exports.select { |_, item| item.is_a?(Types::FuncType) || resource?(item) }
      Types::InstanceType.new(exports)
    end

    # Returns true if *entity* represents a resource type.
    private def resource?(entity : Types::Entity) : Bool
      entity.is_a?(Types::TypeEntity) && entity.type.is_a?(Types::ResourceType)
    end

    # Finds *name* in *items*, falling back to a semver-compatible interface name.
    private def find(items : Hash(String, Types::Entity), name : String) : Types::Entity?
      items.fetch(name) { Component::Names.find_compatible(items, name) }
    end
  end
end
