module Awsm::Bindgen
  # :nodoc:
  # Writes the conversion between a value in memory and the core values that stand
  # for it in the parameters and results of a function.
  #
  # Going through memory makes it possible to convert Crystal values in one way
  # only. Numbers, strings and handles, which are most of what functions pass, do
  # not take this path.
  class Flat
    # Shorthand for `Layouts::Layout`.
    private alias Layout = Layouts::Layout
    # Shorthand for `Layouts::Core`.
    private alias Core = Layouts::Core

    # Creates a flat value converter using *types* for the target scope.
    def initialize(@types : GuestTypes)
    end

    # Returns expressions for the flattened core values of *layout* read from
    # address *from*.
    def load(layout : Layout, from : String) : Array(String)
      case layout.form
      in .scalar?, .flags?  then [scalar(layout, from)]
      in .own?, .borrow?    then [read("Int32", from)]
      in .stream?, .future? then [read("Int32", from)]
      in .error_context?    then [read("Int32", from)]
      in .string?, .list?   then [read("Int32", from), read("Int32", at(from, 4))]
      in .representation?   then raise ArgumentError.new("not a value of a guest")
      in .record?           then layout.children.each_index.flat_map { |i| load(layout.child(i), at(from, layout.offsets[i])) }.to_a
      in .fixed_list?
        element = layout.child(0)
        elements(layout).flat_map { |i| load(element, at(from, i * element.size)) }
      in .variant? then load_variant(layout, from)
      end
    end

    # Returns flattened core value expressions for a variant *layout* at *from*.
    # Slots unused by the active case evaluate to zero.
    private def load_variant(layout : Layout, from : String) : Array(String)
      discriminant = "#{read(discriminant_type(layout), from)}.to_i32!"
      cases = layout.children.map { |child| child ? {child.flat.not_nil!, load(child, at(from, layout.payload_offset))} : nil }
      flat = layout.flat.not_nil!
      slots = flat.each_with_index.skip(1).map do |core, slot|
        choices = cases.each_with_index.compact_map do |item, i|
          next unless item && (value = item[1][slot - 1]?)
          "#{discriminant} == #{i} ? #{widen(value, item[0][slot - 1], core)} : "
        end
        "(#{choices.join}#{zero(core)})"
      end
      [discriminant].concat(slots)
    end

    # Writes statements into *output* that store flattened core *values* of
    # *layout* at address *to*.
    def store(layout : Layout, to : String, values : Array(String), output : Output) : Nil
      case layout.form
      in .scalar?, .flags?                                    then output.line(store_scalar(layout, to, values[0]))
      in .own?, .borrow?, .stream?, .future?, .error_context? then output.line(write(values[0], to))
      in .representation?                                     then raise ArgumentError.new("not a value of a guest")
      in .string?, .list?
        output.line(write(values[0], to))
        output.line(write(values[1], at(to, 4)))
      in .record?
        layout.children.each_index { |i| store_part(layout.child(i), at(to, layout.offsets[i]), values, output) }
      in .fixed_list?
        elements(layout).each { |i| store_part(layout.child(0), at(to, i * layout.child(0).size), values, output) }
      in .variant?
        store_variant(layout, to, values, output)
      end
    end

    # Shifts the core values belonging to *layout* from *values* and stores them
    # at *to* in *output*.
    private def store_part(layout : Layout, to : String, values : Array(String), output : Output) : Nil
      store(layout, to, values.shift(layout.flat.not_nil!.size), output)
    end

    # Writes statements into *output* storing a variant *layout* from flattened
    # *values* at address *to*.
    private def store_variant(layout : Layout, to : String, values : Array(String), output : Output) : Nil
      output.line(write("#{values[0]}.to_#{discriminant_type(layout).downcase.sub("uint", "u")}!", to))
      cases = layout.children.each_with_index.select { |child, _| child && !child.flat.not_nil!.empty? }.to_a
      return if cases.empty?
      flat = layout.flat.not_nil!
      output.line("case #{values[0]}")
      cases.each do |child, i|
        child = child.not_nil!
        payload = child.flat.not_nil!.map_with_index { |core, slot| narrow(values[slot + 1], flat[slot + 1], core) }
        output.section("when #{i}") { store(child, at(to, layout.payload_offset), payload, output) }
      end
      output.line("end")
    end

    # Returns the index range for elements of a fixed-length list *layout*
    # (empty when elements flatten to zero core values).
    private def elements(layout : Layout) : Enumerable(Int64)
      element = layout.child(0)
      count = layout.type.as(Component::Types::ListType).length.not_nil!
      # Elements that are nothing need no code.
      element.flat_count == 0 ? (0_i64...0_i64) : (0_i64...count.to_i64)
    end

    # Returns an expression reading a scalar *layout* from *from* and converting
    # it to its flattened core integer or float type.
    private def scalar(layout : Layout, from : String) : String
      type = scalar_type(layout)
      value = read(type, from)
      type.in?("Int32", "Int64", "Float32", "Float64") ? value : "#{value}.to_i#{layout.flat.not_nil!.first.i64? ? 64 : 32}!"
    end

    # Returns a statement writing core *value* as a scalar *layout* to *to*.
    private def store_scalar(layout : Layout, to : String, value : String) : String
      case type = scalar_type(layout)
      when "Int32", "Int64", "Float32", "Float64" then write(value, to)
      else                                             write("#{value}.to_#{type.downcase.sub("uint", "u").sub("int", "i")}!", to)
      end
    end

    # Returns the Crystal number type used to read a scalar *layout* so signed
    # values are sign-extended.
    private def scalar_type(layout : Layout) : String
      type = layout.type
      return "UInt#{layout.size * 8}" unless type.is_a?(Component::Types::PrimitiveType)
      case type.kind
      when .s8?  then "Int8"
      when .s16? then "Int16"
      when .s32? then "Int32"
      when .s64? then "Int64"
      when .f32? then "Float32"
      when .f64? then "Float64"
      else            "UInt#{layout.size * 8}"
      end
    end

    # Returns the unsigned Crystal integer type name for the discriminant of
    # variant *layout*.
    private def discriminant_type(layout : Layout) : String
      "UInt#{layout.discriminant_size * 8}"
    end

    # Converts core *value* from *from* to the joined variant slot type *to*.
    private def widen(value : String, from : Core, to : Core) : String
      return value if from == to
      value = "#{value}.unsafe_as(#{@types.external(from.f64? ? "Int64" : "Int32")})" if from.f32? || from.f64?
      to.i64? && !from.f64? ? "#{value}.to_u32!.to_i64!" : value
    end

    # Converts core *value* from the joined variant slot type *from* back to
    # *to*.
    private def narrow(value : String, from : Core, to : Core) : String
      return value if from == to
      value = "#{value}.to_i32!" if from.i64? && !to.f64?
      to.f32? || to.f64? ? "#{value}.unsafe_as(#{@types.external(to.f64? ? "Float64" : "Float32")})" : value
    end

    # Returns the Crystal zero literal for core value type *core*.
    private def zero(core : Core) : String
      case core
      when .i32? then "0"
      when .i64? then "0_i64"
      when .f32? then "0_f32"
      else            "0_f64"
      end
    end

    # Returns *address* offset by *offset* bytes.
    private def at(address : String, offset : Int) : String
      @types.at(address, offset)
    end

    # Returns a `Bindings::Memory.read` call reading *type* from *from*.
    private def read(type : String, from : String) : String
      "#{@types.memory("read")}(#{@types.external(type)}, #{from})"
    end

    # Returns a `Bindings::Memory.write` call writing *value* to *to*.
    private def write(value : String, to : String) : String
      "#{@types.memory("write")}(#{value}, #{to})"
    end
  end
end
