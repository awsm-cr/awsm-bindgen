module Awsm::Bindgen
  # :nodoc:
  # Hands out names that differ from each other and from reserved ones, by
  # appending underscores where necessary.
  class Names
    # Words that cannot name variables, and in part methods.
    KEYWORDS = %w(
      abstract alias annotation as asm begin break case class def do else elsif end ensure enum extend false for fun if
      in include instance_sizeof is_a? lib macro module next nil nil? of offsetof out pointerof private protected
      require rescue responds_to? return select self sizeof struct super then true type typeof uninitialized union
      unless until verbatim when while with yield
    )

    # Methods that every object has and that others rely on.
    METHODS = KEYWORDS + %w(
      allocate clone crystal_type_id dup finalize hash initialize inspect itself method_missing not_nil object_id
      pointerof pretty_inspect pretty_print puts raise same tap to_s to_unsafe try unsafe_as
    )

    # Creates a name allocator pre-populated with *reserved* identifiers.
    def initialize(reserved : Enumerable(String) = [] of String)
      @taken = Set(String).new
      @taken.concat(reserved)
    end

    # Reserves and returns *name*, appending underscores until it is unique.
    def allocate(name : String) : String
      until @taken.add?(name)
        name += "_"
      end
      name
    end

    # Returns `true` if *name* is already reserved or allocated.
    def taken?(name : String) : Bool
      @taken.includes?(name)
    end

    # Returns the Crystal constant name for a WIT *name*: `HttpStatus` for
    # `http-status` and `HTTP-status`.
    def self.constant(name : String) : String
      name.split(/[^A-Za-z0-9]+/).join(&.downcase.capitalize)
    end

    # Returns the Crystal method or variable name for a WIT *name*.
    def self.method(name : String) : String
      name.gsub(/[^A-Za-z0-9]+/, "_").downcase
    end
  end
end
