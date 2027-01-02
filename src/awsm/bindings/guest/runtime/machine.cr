# These do nothing by themselves. `awsm-bindgen build` replaces calls of them, and
# changes all functions that may be interrupted. See `Awsm::Bindgen::Interruption`.

# :nodoc:
# Placeholder intrinsic rewritten by `awsm-bindgen build` to trigger a fiber switch.
@[NoInline]
fun __awsm_switch : Nil
  asm("" ::: "memory" : "volatile")
end

# :nodoc:
# Placeholder intrinsic rewritten by `awsm-bindgen build` to trigger a garbage collection.
@[NoInline]
fun __awsm_collect : Nil
  asm("nop" ::: "memory" : "volatile")
end

# :nodoc:
# Placeholder intrinsic marking an interruption boundary for `awsm-bindgen build`.
@[NoInline]
fun __awsm_boundary : Nil
  asm("nop\nnop" ::: "memory" : "volatile")
end

# :nodoc:
# Placeholder intrinsic indicating the enclosing function does not allocate for interruption analysis.
@[NoInline]
fun __awsm_quiet : Nil
  asm("nop\nnop\nnop" ::: "memory" : "volatile")
end

# :nodoc:
# Placeholder intrinsic indicating the enclosing function allocates for interruption analysis.
@[NoInline]
fun __awsm_allocates : Nil
  asm("nop\nnop\nnop\nnop" ::: "memory" : "volatile")
end

# :nodoc:
# Called when `Machine.due` is not 0, from all over the program: whatever allocates again
# and again comes by such a place.
@[NoInline]
fun __awsm_safepoint : Nil
  Awsm::Bindings::Runtime::Machine.due = 0
  Awsm::Bindings::Runtime::Heap.collect?
end

# :nodoc:
# Called when a function needs more of the stack than there is.
@[NoInline]
fun __awsm_overflow : Nil
  # What follows must not end up here again.
  Awsm::Bindings::Runtime::Machine.limit = 0_u32
  Crystal::System.print_error "Stack overflow\n"
  LibC.abort
end

module Awsm::Bindings::Runtime
  # :nodoc:
  # What functions that can be interrupted have in common with those that run them. There
  # is also where constant data ends, or 0 if `awsm-bindgen build` does not know that, and
  # whether something runs during which no garbage can be collected.
  module Machine
    # While functions are being left.
    LEAVING = -1

    {% for name, type in {state: Int32, frames: UInt32, limit: UInt32, due: Int32, constants: UInt32, held: Int32} %}
      # Reads the `__awsm_{{name}}` WebAssembly global.
      @[AlwaysInline]
      def self.{{name}} : {{type}}
        value = uninitialized {{type}}
        asm({{"global.get __awsm_#{name}\nlocal.set $0"}} : "=r"(value) ::: "volatile")
        value
      end

      # Writes *value* to the `__awsm_{{name}}` WebAssembly global.
      @[AlwaysInline]
      def self.{{name}}=(value : {{type}}) : Nil
        asm({{"local.get $0\nglobal.set __awsm_#{name}"}} :: "r"(value) : "memory" : "volatile")
      end
    {% end %}

    # The end of the stack that is in use.
    @[AlwaysInline]
    def self.stack_pointer : UInt32
      value = uninitialized UInt32
      asm("global.get __stack_pointer\nlocal.set $0" : "=r"(value) ::: "volatile")
      value
    end

    # Sets the WebAssembly `__stack_pointer` global to *value*.
    @[AlwaysInline]
    def self.stack_pointer=(value : UInt32) : Nil
      asm("local.get $0\nglobal.set __stack_pointer" :: "r"(value) : "memory" : "volatile")
    end

    # Whether the last function that was called has not returned, but was interrupted.
    @[AlwaysInline]
    def self.interrupted? : Bool
      state == LEAVING
    end

    # Continues what was interrupted when its first function is called next. It gets
    # its place from what it has saved. Safepoints must let it pass.
    @[AlwaysInline]
    def self.continue : Nil
      self.due = 1
      self.state = 1
    end
  end
end
