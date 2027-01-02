module Awsm::Bindgen
  # :nodoc:
  # Generates bindings for components.
  class GuestGenerator < Generator
    # Bytes of the metadata in one line.
    private LINE = 40

    @layouts = Layouts.new

    # Creates a guest binding generator for *world* under an optional
    # *module_name*.
    def initialize(world : WIT::World, module_name : String?)
      super
      @symbols = Symbols.new(@plan.root.name)
      @endpoints = Endpoints.new(@plan, @layouts)
      @definitions = String::Builder.new
    end

    # Returns the support library path required by generated guest bindings.
    protected def support : String
      "awsm-bindgen/guest"
    end

    # Returns constant names reserved by the guest generator in each scope.
    protected def reserved : Plan::Reserved
      Plan::Reserved.new(
        root: [GuestImports::NAME, GuestExports::BUILTINS, GuestExports::GUEST, Endpoints::NAME],
        imports: [GuestImports::NAME],
        exports: [GuestExports::BUILTINS, GuestExports::GUEST])
    end

    # Emits root types, root imports/exports, imported and exported interface
    # modules, and stream/future endpoint helpers into *output*.
    protected def write_root(output : Output) : Nil
      definitions = Output.new(@definitions)
      write_types(@plan.main, output)
      GuestImports.new(@plan, @plan.main, output, @layouts, @endpoints).write(["guest", "implement"])
      exports(@plan.main, @plan.functions, output, definitions).write
      write_units(output, @plan.root, @plan.imports.map { |unit| {unit, nil} }) do |unit, _|
        write_module(unit, output) { GuestImports.new(@plan, unit, output, @layouts, @endpoints).write }
      end
      unless @plan.exports.empty?
        output.definition("module Exports") do
          write_units(output, @plan.exports_root, @plan.exports.map { |unit| {unit, nil} }) do |unit, _|
            write_module(unit, output) { exports(unit, unit.functions, output, definitions).write }
          end
        end
      end
      @endpoints.write(output)
    end

    # Emits a module for *unit* into *output* with its type definitions, then
    # yields to emit its imports or exports.
    private def write_module(unit : Unit, output : Output, & : ->) : Nil
      output.docs(unit.item.metadata)
      output.definition("module #{unit.scope.name}") do
        write_types(unit, output)
        yield
      end
    end

    # Emits guest type definitions for *unit* into *output*.
    private def write_types(unit : Unit, output : Output) : Nil
      GuestDefinitions.new(@plan, unit, output, @layouts, @endpoints).write
    end

    # Builds a `GuestExports` writer for *unit* and its *functions*, writing
    # Crystal modules to *output* and core export functions to *definitions*.
    private def exports(unit : Unit, functions : Array(WIT::Function), output : Output, definitions : Output) : GuestExports
      GuestExports.new(@plan, unit, functions, unit.key, output, definitions, @layouts, @endpoints, @symbols)
    end

    # Writes the core functions, and the type of the world by which a component is
    # made of the program.
    protected def write_rest(output : Output) : Nil
      output.gap
      @definitions.to_s.each_line { |line| line.empty? ? output.gap : output.line(line) }
      asynchronous = @plan.functions.any?(&.async?) || @plan.exports.any?(&.functions.any?(&.async?))
      output.line("Awsm::Bindings::Task.support_timers") if asynchronous
      output.gap
      output.comment("The type of the world, for tools that make a component of the module.")
      name = @symbols.metadata
      output.block("fun #{name} : Void") do
        section = "#{WIT::ModuleMetadata::SECTION}:#{@plan.root.name}"
        output.line("asm(\".section \\\".custom_section.#{section}\\\",\\\"\\\",@")
        WIT::ModuleMetadata.encode(@plan.world).each_slice(LINE) do |bytes|
          output.raw(".ascii \\\"#{bytes.join { |byte| escape(byte) }}\\\"")
        end
        output.raw(".section .text.#{name},\\\"\\\",@\" :::: \"volatile\")")
      end
    end

    # Escapes *byte* for an assembler `.ascii` directive embedded in a Crystal
    # string literal.
    private def escape(byte : UInt8) : String
      char = byte.unsafe_chr
      return char.to_s if char.ascii_alphanumeric? || char.in?('-', '_', ':', '/', '.', '@', ' ')
      "\\\\#{byte.to_s(8).rjust(3, '0')}"
    end
  end
end
