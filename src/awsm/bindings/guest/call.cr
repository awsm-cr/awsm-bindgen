module Awsm::Bindings
  # :nodoc:
  # What has to be cleaned up after a call: memory that arguments or results are
  # in, and handles that were lent to the component for the duration of the call.
  class Call
    # Pieces of memory start with the address of the one before, and what they are
    # for comes after that. The size keeps the alignment.
    private HEADER = 16

    # The call of an export whose results the caller has yet to read.
    @@returned : Call?

    @last = Pointer(UInt8).null
    @borrowed : Array(ImportedResource)?

    # Allocates memory that is freed at the end of the call.
    def allocate(size : Int) : UInt8*
      # The collector has to see what the arguments refer to.
      piece = GC.malloc(LibC::SizeT.new(size.to_i64 + HEADER)).as(UInt8*)
      piece.as(UInt8**).value = @last
      @last = piece
      piece + HEADER
    end

    # Keeps an object that only the host knows during the call.
    def hold(pointer : Pointer) : Nil
      allocate(sizeof(Void*)).as(Void**).value = pointer.as(Void*)
    end

    # Takes note of a handle that the component must not keep.
    def borrow(resource : T) : T forall T
      (@borrowed ||= [] of ImportedResource) << resource
      resource
    end

    # Ends the use of borrowed handles, before the call returns.
    def return_borrowed : Nil
      @borrowed.try &.each { |resource| resource.drop if resource.live? }
      @borrowed = nil
    end

    # Frees all memory of the call, and the object itself.
    def free : Nil
      until (piece = @last).null?
        @last = piece.as(UInt8**).value
        GC.free(piece.as(Void*))
      end
      GC.free(Pointer(Void).new(object_id))
    end

    # Keeps the memory until the caller has read the results.
    def keep : Nil
      @@returned = self
    end

    # Frees what the last call kept.
    def self.finish : Nil
      @@returned.try(&.free)
      @@returned = nil
    end
  end
end
