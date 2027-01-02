module Awsm::Bindings
  # A resource that the component imports. The generated subclasses have its
  # methods.
  #
  # A handle belongs to the component, which has to `#drop` it or pass it on: no
  # garbage collector does that. Only arguments that WIT declares as `borrow` are
  # dropped when the exported function returns.
  #
  # ```
  # handle = ImportedFile.open("data.txt")
  # begin
  #   data = handle.read
  # ensure
  #   handle.drop
  # end
  # ```
  abstract class ImportedResource
    # :nodoc:
    # Wraps a raw component model resource *handle*.
    def initialize(@handle : Int32)
    end

    # Whether the handle was neither dropped nor given away.
    def live? : Bool
      @handle != 0
    end

    # The number by which the component model knows the resource. Raises after the
    # resource was dropped or given away, as all methods do.
    def handle : Int32
      return @handle if live?
      raise "the handle to a #{self.class} was dropped or given away"
    end

    # :nodoc:
    # Gives the handle away.
    def release : Int32
      handle = self.handle
      @handle = 0
      handle
    end

    # Destroys the resource, or ends the use of a borrowed one.
    def drop : Nil
      drop_handle(release)
    end

    # Calls the resource-specific canonical ABI drop intrinsic for *handle*.
    protected abstract def drop_handle(handle : Int32) : Nil
  end

  # :nodoc:
  # A resource that the component implements by objects of type `T`.
  class ExportedResource(T)
    # What the component model stores the address of for a resource.
    private class Entry(T)
      # Returns the Crystal object backing this exported resource handle.
      getter object : T

      # Whether the component got the resource back, so that it is not destroyed
      # along with the handle.
      property? taken = false

      # Creates a resource entry wrapping *object*.
      def initialize(@object : T)
      end
    end

    # All there are, because the garbage collector does not know which ones the
    # component model has.
    @entries = Set(Entry(T)).new

    # These are the builtins for the resource.
    def initialize(@new : Int32 -> Int32, @representation : Int32 -> Int32, @drop : Int32 -> Nil)
    end

    # Makes a handle for the object, to be given away.
    def give(object : T) : Int32
      entry = Entry(T).new(object)
      @entries << entry
      @new.call(entry.object_id.to_u32!.to_i32!)
    end

    # Takes the object out of a handle that was given to the component.
    def take(handle : Int32) : T
      entry = entry(@representation.call(handle))
      entry.taken = true
      object = entry.object
      @drop.call(handle)
      object
    end

    # The object of a handle that was lent to the component, which gets the
    # representation in its place.
    def get(representation : Int32) : T
      entry(representation).object
    end

    # Called when the last handle was dropped.
    def destroy(representation : Int32) : Nil
      entry = entry(representation)
      entry.object.drop unless entry.taken?
      @entries.delete(entry)
    end

    # Recovers the `Entry(T)` object from its linear memory *representation* address.
    private def entry(representation : Int32) : Entry(T)
      Memory.pointer(representation).as(Void*).as(Entry(T))
    end
  end
end
