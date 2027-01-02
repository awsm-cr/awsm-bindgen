# The C library takes an `Int32` where Crystal's standard library passes an `Int64`,
# which would be a trap instead of a call.
module Math
  # :nodoc:
  # Scales *value* by `2**exp`, clamping *exp* to `Int32` for WASI's `scalbnf`.
  def scalbln(value : Float32, exp : Int64)
    scalbn(value, exp.clamp(Int32::MIN, Int32::MAX).to_i32!)
  end

  # :nodoc:
  # Scales *value* by `2**exp`, clamping *exp* to `Int32` for WASI's `scalbn`.
  def scalbln(value : Float64, exp : Int64) : Float64
    scalbn(value, exp.clamp(Int32::MIN, Int32::MAX).to_i32!)
  end
end
