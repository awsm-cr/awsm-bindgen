# Types that generated bindings use for what Crystal has no equivalent of.
module Awsm::Bindings
  # The `ok` case of a `result<T, E>`, which is `Ok(T) | Err(E)` in Crystal.
  #
  # ```
  # result = files.open("notes.txt")
  # result.is_a?(Ok) ? result.value : raise result.error.to_s
  # ```
  struct Ok(T)
    getter value : T

    def initialize(@value : T)
    end

    # The `ok` case without a payload.
    def self.new : Ok(Nil)
      Ok(Nil).new(nil)
    end
  end

  # The `error` case of a `result<T, E>`.
  #
  struct Err(E)
    getter error : E

    def initialize(@error : E)
    end

    # The `error` case without a payload.
    def self.new : Err(Nil)
      Err(Nil).new(nil)
    end
  end

  # The `some` case of an `option` whose payload can be nil itself: an
  # `option<option<u8>>` is a `Some(UInt8?)?`.
  struct Some(T)
    getter value : T

    def initialize(@value : T)
    end
  end
end
