module Awsm::Bindings
  # :nodoc:
  # Reads and writes values as they are in the memory of a component.
  #
  # What the component receives is in memory that was allocated for it by
  # `cabi_realloc`. Reading takes that over: it is freed once its content has been
  # converted. What the component passes on is only borrowed, and has to stay until the
  # call is over.
  module Memory
    # Converts a Crystal *pointer* into a 32-bit WebAssembly linear memory address.
    def self.address(pointer : Pointer) : Int32
      pointer.address.to_u32!.to_i32!
    end

    # Converts a 32-bit WebAssembly linear memory *address* into a `UInt8*` pointer.
    def self.pointer(address : Int32) : UInt8*
      Pointer(UInt8).new(address.to_u32!.to_u64)
    end

    # Frees the allocation at *pointer* via `GC.free`.
    def self.free(pointer : UInt8*) : Nil
      GC.free(pointer.as(Void*))
    end

    # Frees what the canonical ABI allocated. Nothing is for no bytes.
    def self.free(pointer : UInt8*, size : Int32) : Nil
      free(pointer) if size > 0
    end

    # Reads a number, `Bool`, `Char`, `String` or `Bytes`.
    def self.read(type : T.class, from : UInt8*) : T forall T
      {% if T == Bool %}
        from.value != 0
      {% elsif T == Char %}
        from.as(UInt32*).value.unsafe_chr
      {% elsif T == String %}
        string(*pair(from))
      {% elsif T == Bytes %}
        bytes(*pair(from))
      {% else %}
        from.as(T*).value
      {% end %}
    end

    # Writes what `.read` reads.
    def self.write(value : T, to : UInt8*) : Nil forall T
      {% if T == Bool %}
        to.value = value ? 1_u8 : 0_u8
      {% elsif T == Char %}
        to.as(Int32*).value = value.ord
      {% elsif T == String %}
        write_pair(value.to_unsafe, value.bytesize, to)
      {% elsif T == Bytes %}
        write_pair(value.to_unsafe, value.size, to)
      {% else %}
        to.as(T*).value = value
      {% end %}
    end

    # Address and size of a list.
    private def self.pair(from : UInt8*) : {Int32, Int32}
      numbers = from.as(Int32*)
      {numbers[0], numbers[1]}
    end

    # Writes the linear memory address of *items* and its *size* as a two-`Int32` pair at *to*.
    private def self.write_pair(items : Pointer, size : Int32, to : UInt8*) : Nil
      numbers = to.as(Int32*)
      numbers[0] = address(items)
      numbers[1] = size
    end

    # Copies a UTF-8 string of *size* bytes from *address* and frees the ABI buffer.
    def self.string(address : Int32, size : Int32) : String
      from = pointer(address)
      string = String.new(from, size)
      free(from, size)
      string
    end

    # Wraps *size* bytes at *address* allocated by the host into a `Bytes` slice.
    @[NoInline]
    def self.bytes(address : Int32, size : Int32) : Bytes
      # The host has allocated them.
      __awsm_allocates
      size == 0 ? Bytes.empty : Bytes.new(pointer(address), size)
    end

    # Reads a list. The block reads an element of `size` bytes.
    def self.read_list(from : UInt8*, type : Array(T).class, size : Int32, & : UInt8* -> T) : Array(T) forall T
      address, count = pair(from)
      items = pointer(address)
      array = Array(T).new(count) { |i| yield items + i * size }
      free(items, count * size)
      array
    end

    # Writes a list. The block writes an element of `size` bytes.
    def self.write_list(value : Array(T), to : UInt8*, size : Int32, call : Call, & : T, UInt8* ->) : Nil forall T
      items = call.allocate(value.size.to_i64 * size)
      value.each_with_index { |item, i| yield item, items + i * size }
      write_pair(items, value.size, to)
    end

    # Writes a list of numbers, which are in the array as they have to be.
    def self.write_numbers(value : Array(T), to : UInt8*) : Nil forall T
      write_pair(value.to_unsafe, value.size, to)
    end

    # Reads the elements of a list with a fixed length, which are in place.
    def self.read_fixed(from : UInt8*, type : Array(T).class, count : Int32, size : Int32, & : UInt8* -> T) : Array(T) forall T
      Array(T).new(count) { |i| yield from + i * size }
    end

    # Copies *count* inline bytes from *from* into a newly allocated `Bytes` slice.
    def self.read_fixed(from : UInt8*, count : Int32) : Bytes
      Bytes.new(count) { |i| from[i] }
    end

    # Writes a fixed-length `Array(T)` of *count* elements of *size* bytes inline at *to*.
    def self.write_fixed(value : Array(T), to : UInt8*, count : Int32, size : Int32, & : T, UInt8* ->) : Nil forall T
      check_length(value, count)
      value.each_with_index { |item, i| yield item, to + i * size }
    end

    # Writes a fixed-length `Bytes` slice of *count* bytes inline at *to*.
    def self.write_fixed(value : Bytes, to : UInt8*, count : Int32) : Nil
      check_length(value, count)
      value.copy_to(to, count)
    end

    # Raises `ArgumentError` unless *value* has exactly *count* elements.
    private def self.check_length(value, count : Int32) : Nil
      raise ArgumentError.new("expected #{count} elements, got #{value.size}") unless value.size == count
    end

    # Reads a map. The block reads an entry of `size` bytes.
    def self.read_map(from : UInt8*, type : Hash(K, V).class, size : Int32, & : UInt8* -> {K, V}) : Hash(K, V) forall K, V
      address, count = pair(from)
      items = pointer(address)
      hash = Hash(K, V).new(initial_capacity: count)
      count.times do |i|
        key, value = yield items + i * size
        hash[key] = value
      end
      free(items, count * size)
      hash
    end

    # Writes a `Hash(K, V)` into memory allocated from *call*, yielding each key-value pair and entry pointer.
    def self.write_map(value : Hash(K, V), to : UInt8*, size : Int32, call : Call, & : K, V, UInt8* ->) : Nil forall K, V
      items = call.allocate(value.size.to_i64 * size)
      count = 0
      value.each do |key, item|
        yield key, item, items + count * size
        count += 1
      end
      write_pair(items, count, to)
    end

    # Writes an `option`. The block writes its payload.
    def self.write_option(value : T, to : UInt8*, &) : Nil forall T
      to.value = value.nil? ? 0_u8 : 1_u8
      yield value unless value.nil?
    end

    # Writes a `result`. The block writes its payload.
    def self.write_result(value : T, to : UInt8*, &) : Nil forall T
      to.value = value.is_a?(Ok) ? 0_u8 : 1_u8
      yield value
    end

    # Yields a value to write several parts of it.
    def self.write_parts(value : T, & : T ->) : Nil forall T
      yield value
    end
  end
end
