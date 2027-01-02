module Awsm::Bindings
  # :nodoc:
  # The builtins for a type of stream or future, and how its values are in memory.
  # They are generated, since their names have a function of the world in them.
  abstract class Endpoint(T)
    # Bit shift for the element count in read/write status results.
    COUNT = 4

    # Status code indicating a read or write operation completed normally.
    COMPLETED = 0

    # Makes a pair of ends. The lower half is the reading one.
    abstract def new_ends : Int64

    # Starts reading up to *count* elements from *handle* into *to*.
    abstract def read(handle : Int32, to : UInt8*, count : Int32) : Int32

    # Starts writing up to *count* elements to *handle* from *from*.
    abstract def write(handle : Int32, from : UInt8*, count : Int32) : Int32

    # Drops the readable end *handle*.
    abstract def drop_readable(handle : Int32) : Nil

    # Drops the writable end *handle*.
    abstract def drop_writable(handle : Int32) : Nil

    # The size of an element in memory.
    abstract def size : Int32

    # Loads an element of type `T` from linear memory at *from* within *call*.
    abstract def load(from : UInt8*, call : Call) : T

    # Stores *value* into linear memory at *to* within *call*.
    abstract def store(value : T, to : UInt8*, call : Call) : Nil

    # Creates a new `{reader, writer}` handle pair.
    def ends : {Int32, Int32}
      ends = new_ends
      {ends.to_i32!, (ends >> 32).to_i32!}
    end

    # Reads up to `count` elements, and waits for them if necessary. Returns the
    # result. The memory belongs to `call`.
    def receive(handle : Int32, to : UInt8*, count : Int32, call : Call) : Int32
      result = read(handle, to, count)
      result == Task::BLOCKED ? Task.wait(handle, call) : result
    end

    # Writes elements, and waits until the other side has taken some of them.
    # Returns the result.
    def send(handle : Int32, from : UInt8*, count : Int32, call : Call) : Int32
      result = write(handle, from, count)
      result == Task::BLOCKED ? Task.wait(handle, call) : result
    end
  end
end
