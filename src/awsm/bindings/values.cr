# Types that generated bindings use for what Crystal has no equivalent of.
module Awsm::Bindings
  # The `ok` case of a `result<T, E>`, which is `Ok(T) | Err(E)` in Crystal.
  #
  # ```
  # result = files.open("notes.txt")
  # result.is_a?(Ok) ? result.value : raise result.error.to_s
  # ```
  struct Ok(T)
    # Returns the success payload.
    getter value : T

    # Creates an `Ok` result carrying *value*.
    def initialize(@value : T)
    end

    # The `ok` case without a payload.
    def self.new : Ok(Nil)
      Ok(Nil).new(nil)
    end
  end

  # The `error` case of a `result<T, E>`.
  #
  # ```
  # err = Awsm::Bindings::Err.new("not found")
  # err.error # => "not found"
  # ```
  struct Err(E)
    # Returns the error payload.
    getter error : E

    # Creates an `Err` result carrying *error*.
    def initialize(@error : E)
    end

    # The `error` case without a payload.
    def self.new : Err(Nil)
      Err(Nil).new(nil)
    end
  end

  # The `some` case of an `option` whose payload can be nil itself: an
  # `option<option<u8>>` is a `Some(UInt8?)?`.
  #
  # ```
  # nested : Awsm::Bindings::Some(UInt8?)? = Awsm::Bindings::Some(UInt8?).new(nil)
  # nested.try(&.value) # => nil
  # ```
  struct Some(T)
    # Returns the wrapped optional payload.
    getter value : T

    # Creates a `Some` wrapper carrying *value*.
    def initialize(@value : T)
    end
  end
end
