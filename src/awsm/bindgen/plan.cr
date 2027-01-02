module Awsm::Bindgen
  # :nodoc:
  # Decides what is generated for a world, and gives everything its place.
  #
  # ```text
  # App                         the world: its types, and Host or Guest
  # App::Wasi::Io::Poll         an imported interface
  # App::Log                    one that is imported by a plain name
  # App::Exports::Wasi::Io::…   the same for exports
  # ```
  class Plan
    # Constants of the root module besides `Exports`, and of modules for imported
    # and exported interfaces.
    record Reserved, root : Array(String), imports : Array(String), exports : Array(String)

    # The WIT world being generated.
    getter world : WIT::World

    # The root Crystal module scope for the generated world.
    getter root : Scope

    # The module for exported interfaces.
    getter exports_root : Scope

    # The items of the world itself.
    getter main : Unit

    # Units for all imported interfaces of the world.
    getter imports = [] of Unit

    # Units for all exported interfaces of the world.
    getter exports = [] of Unit

    # Functions that the world itself exports.
    getter functions : Array(WIT::Function)

    # Plans all scopes and units for *world* under *module_name*, reserving names
    # from *reserved*.
    #
    # *external* names imported interfaces that something else provides, or their
    # packages or namespaces. Raises `ArgumentError` if an entry in *external*
    # matches no imported interface.
    def initialize(@world : WIT::World, module_name : String, @reserved : Reserved, @external = [] of String)
      @root = Scope.new(module_name, nil, @reserved.root + ["Exports"])
      @packages = {} of {Scope, String} => Scope
      @versions = {} of {String, String} => Set(String?)
      each_interface { |_, interface| package_versions(interface.package) << interface.package.version }
      imports = interfaces(@world.imports)
      exports = interfaces(@world.exports)
      @exports_root = @root.reserved("Exports")
      # Packages come first, so that their names do not depend on other items.
      places = {imports.map { |key, item| place(@root, key, item) }, exports.map { |key, item| place(@exports_root, key, item) }}
      types = @world.imports.select { |_, item| item.is_a?(WIT::TypeDef) }.transform_values(&.as(WIT::TypeDef))
      @main = Unit.new(nil, @world, @root, types, functions(@world.imports))
      @functions = functions(@world.exports)
      add(imports, places[0], @imports)
      add(exports, places[1], @exports, exported: true)
      @external.each do |name|
        next if @imports.any? { |unit| within?(unit.key.not_nil!, name) }
        raise ArgumentError.new("the world `#{@world.name}` imports nothing of #{name.inspect}")
      end
    end

    # Uses of types that may be written. Types without a name are written out
    # wherever they are used, so a few of them can stand for more code than fits in
    # memory.
    private MAX_TYPES = 2_000_000

    @types = 0

    # Accounts for writing a type once. Raises `WIT::ResolutionError` if there are
    # too many.
    def count_type : Nil
      @types += 1
      raise WIT::ResolutionError.new("the types of world `#{@world.name}` are too large when written out") if @types > MAX_TYPES
    end

    @direct = {} of WIT::TypeDef => Bool

    # Whether hosts can take values of the type from the memory of a component, and put
    # them there: whether it has no resources, streams, futures or `error-context`s.
    def direct?(type : WIT::Definition?) : Bool
      case type
      in Nil, WIT::EnumType, WIT::FlagsType then true
      in Component::AST::Primitive          then !type.error_context?
      in WIT::TypeDef                       then @direct.fetch(type) { @direct[type] = direct?(type.definition) }
      in WIT::ListType                      then direct?(type.element)
      in WIT::MapType                       then direct?(type.key) && direct?(type.value)
      in WIT::OptionType                    then direct?(type.payload)
      in WIT::ResultType                    then direct?(type.ok) && direct?(type.error)
      in WIT::TupleType                     then type.types.all? { |item| direct?(item) }
      in WIT::RecordType                    then type.fields.all? { |field| direct?(field.type) }
      in WIT::VariantType, WIT::UnionType   then type.cases.all? { |item| direct?(item.type) }
      in WIT::OwnType, WIT::BorrowType      then false
      in WIT::StreamType, WIT::FutureType   then false
      in WIT::ResourceType                  then false
      end
    end

    # The unit that a type belongs to when it is used in the given one.
    def owner(type : WIT::TypeDef, unit : Unit) : Unit
      owner = type.owner
      return unit if owner == unit.item
      return @main if owner.is_a?(WIT::World)
      found = find(@exports, owner) if unit.exported?
      found || find(@imports, owner) || raise WIT::ResolutionError.new("world `#{@world.name}` lacks the interface of type `#{type.name}`")
    end

    # Follows a type to its definition, which is not another name.
    def original(type : WIT::TypeDef, unit : Unit) : {WIT::TypeDef, Unit}
      unit = owner(type, unit)
      while (definition = type.definition).is_a?(WIT::TypeDef)
        type = definition
        unit = owner(type, unit)
      end
      {type, unit}
    end

    # Finds the unit in *units* corresponding to the non-inline *interface*, if any.
    private def find(units : Array(Unit), interface : WIT::Interface) : Unit?
      units.find { |unit| unit.item == interface && unit.key == interface.id }
    end

    # Extracts the top-level functions from a world import or export map *items*.
    private def functions(items) : Array(WIT::Function)
      items.values.compact_map(&.as?(WIT::Function))
    end

    # Extracts `{key, interface}` pairs from a world import or export map *items*.
    private def interfaces(items) : Array({String, WIT::Interface})
      items.compact_map { |key, item| {key, item.interface} if item.is_a?(WIT::InterfaceItem) }
    end

    # Yields each imported and exported `{key, interface}` pair of the world.
    private def each_interface(& : String, WIT::Interface ->) : Nil
      {@world.imports, @world.exports}.each do |items|
        interfaces(items).each { |key, interface| yield key, interface }
      end
    end

    # Returns the set of seen versions for *package*'s namespace and name.
    private def package_versions(package) : Set(String?)
      @versions[{package.namespace, package.name}] ||= Set(String?).new
    end

    # The module that is to contain the one of the interface, and its name.
    private def place(root : Scope, key : String, interface : WIT::Interface) : {Scope, String}
      return {root, key} unless key == interface.id
      package = interface.package
      parts = package.namespace.split(':') + package.name.split('/')
      name = parts.pop
      scope = parts.reduce(root) { |parent, part| @packages[{parent, part}] ||= parent.nested(part) }
      version = package.version || "0" if package_versions(package).size > 1
      {@packages[{scope, "#{name}@#{version}"}] ||= scope.nested(name, version: version), interface.name.not_nil!}
    end

    # Whether an interface is the one of that name, or in the package or namespace.
    private def within?(interface : String, name : String) : Bool
      interface.starts_with?(name) && {nil, ':', '/', '@'}.includes?(interface[name.size]?)
    end

    # Allocates scopes and appends a `Unit` for each interface in *interfaces* at
    # its corresponding parent scope and name in *places* into *units*.
    private def add(interfaces, places, units : Array(Unit), exported : Bool = false) : Nil
      interfaces.zip(places) do |(key, interface), (parent, name)|
        scope = parent.nested(name, exported ? @reserved.exports : @reserved.imports)
        units << Unit.new(key, interface, scope, interface.types, interface.functions.values, exported, !exported && @external.any? { |name| within?(key, name) })
      end
    end
  end
end
