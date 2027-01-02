module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Finds out where the constant data of a program is.
    #
    # It never refers to objects, but tables of numbers have a lot that look like
    # addresses. The garbage collector would keep what is there. So it skips
    # the segment that the linker puts first.
    module Constants
      # Name of the read-only data segment in the WebAssembly name section.
      private NAME = ".rodata"

      # The subsection of the names of data segments.
      private SEGMENTS = 9

      # Returns the address after constant data that all other data follows, or 0 if that
      # is not known.
      def self.end(module mod : AST::Module) : UInt32
        index = names(mod).key_for?(NAME)
        segment = index && mod.data[index]?
        return 0_u32 unless segment && (start = address(segment))
        return 0_u32 if mod.data.any? { |other| (address = address(other)).nil? || address < start }
        start &+ segment.init.size
      end

      # Returns the constant base address of data *segment*, or `nil` if its offset
      # is not a single `i32.const` instruction.
      private def self.address(segment : AST::Data) : UInt32?
        offset = segment.offset
        first = offset[0]? if offset && offset.size == 1
        first.value.to_u32! if first.is_a?(AST::I32ConstInstruction)
      end

      # The names of data segments by index. Whatever is wrong with them, they are only
      # a hint.
      private def self.names(mod : AST::Module) : Hash(UInt32, String)
        names = {} of UInt32 => String
        section = mod.custom_sections.find(&.name.== "name") || return names
        io = IO::Memory.new(section.data, writable: false)
        while kind = io.read_byte
          size = LEB128.read_u32(io)
          unless kind == SEGMENTS
            io.skip(size)
            next
          end
          LEB128.read_u32(io).times do
            index = LEB128.read_u32(io)
            names[index] = io.read_string(LEB128.read_u32(io))
          end
        end
        names
      rescue IO::Error | Error::Base
        {} of UInt32 => String
      end
    end
  end
end
