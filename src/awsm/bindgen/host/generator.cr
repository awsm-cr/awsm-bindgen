module Awsm::Bindgen
  # :nodoc:
  # Generates bindings for programs that run components.
  class HostGenerator < Generator
    # Returns the support library path required by generated host bindings.
    protected def support : String
      "awsm-bindgen/bindings"
    end

    # Returns constant names reserved by the host generator in each scope.
    protected def reserved : Plan::Reserved
      Plan::Reserved.new(root: ["WORLD", "Host", "Instance"], imports: ["Host"], exports: [] of String)
    end

    # Emits the world constant, root definitions, imported interface modules,
    # exported interface modules, and the `Instance` wrapper into *output*.
    protected def write_root(output : Output) : Nil
      imports = @plan.imports.map { |unit| {unit, Imports.new(@plan, unit, output)} }
      write_world(output)
      write_main(output, imports.select { |unit, imports| imports.types_only? && !unit.external? }.map(&.[0]))
      write_units(output, @plan.root, imports) { |unit, imports| write_import(output, unit, imports) }
      exports = Exports.new(@plan, output)
      unless @plan.exports.empty?
        output.definition("module Exports") do
          write_units(output, @plan.exports_root, @plan.exports.map { |unit| {unit, exports} }) { |unit, exports| exports.write_interface(unit) }
        end
      end
      exports.write_instance
    end

    # Emits the `WORLD` constant containing the Base64-encoded WIT world and its
    # resource type registry into *output*.
    private def write_world(output : Output) : Nil
      types = HostTypes.new(@plan, @plan.main, @plan.root)
      output.line("# :nodoc:")
      external, own = [@plan.main].concat(@plan.imports)
        .flat_map { |unit| unit.resources.map { |resource| {unit, resource} } }
        .partition(&.[0].external?)
      type = "of {#{types.external("String")}?, #{types.external("String")}} => #{types.runtime("HostResourceType")}"
      close = "} #{type}#{", [#{external.join(", ") { |unit, resource| {unit.key, resource.name}.inspect }}]" unless external.empty?})"
      output.line("WORLD = #{types.bindings("World")}.new(<<-BASE64, {#{close if own.empty?}")
      encoded = Base64.strict_encode(Component::WIT::Encoder.encode(@plan.world))
      encoded.scan(/.{1,100}/) { |line| output.line("  #{line[0]}") }
      output.line("  BASE64")
      return output.gap if own.empty?
      output.table(own.map do |unit, resource|
        {"  {#{unit.key.inspect}, #{resource.name.inspect}}", "=> #{@plan.root.reference(unit.scope(resource))}::TYPE,"}
      end)
      output.line(close)
      output.gap
    end

    # Writes what belongs to the world itself into *output*. Interfaces in
    # *types_only* have only type definitions and are linked along with it.
    private def write_main(output : Output, types_only : Array(Unit)) : Nil
      HostDefinitions.new(@plan, @plan.main, output).write
      imports = Imports.new(@plan, @plan.main, output)
      imports.write
      imports.write_link do
        types_only.each { |unit| output.line("linker.interface(#{unit.key.inspect}) { }") }
      end
      types = HostTypes.new(@plan, @plan.main, @plan.root)
      output.comment("Instantiates a component for this world. All imports of the component must be defined in `linker`.")
      output.line("#")
      output.comment("Raises `Awsm::Component::LinkError` if the component imports or exports something else than the world says.")
      params = "store : #{types.runtime("Store")}, linker : #{types.runtime("Linker")}, component : #{types.runtime("CompiledComponent")}"
      output.definition("def self.instantiate(#{params}) : Instance") do
        output.line("Instance.new(WORLD.instantiate(store, linker, component))")
      end
    end

    # Emits the module, type definitions, host traits, and linker helper for an
    # imported interface *unit* using *imports* into *output*.
    private def write_import(output : Output, unit : Unit, imports : Imports) : Nil
      output.docs(unit.item.metadata)
      output.definition("module #{unit.scope.name}") do
        HostDefinitions.new(@plan, unit, output).write
        imports.write
        imports.write_link { } unless imports.types_only? || unit.external?
      end
    end
  end
end
