# Tables of characters are filled when they are first used. This happens in functions
# that others call for every character, like `Char#whitespace?`. These should not be
# prepared for garbage collections because of that.

# :nodoc:
module Unicode
  # :nodoc:
  # Checks whether *char* is Unicode whitespace without triggering GC interruption.
  @[NoInline]
  def self.whitespace?(char : Char) : Bool
    Awsm::Bindings::Runtime.uninterrupted { previous_def }
  end

  {% for signature, statement in {
                                   "array : Array, value"      => "array << value",
                                   "array : Array, *values"    => "array << values",
                                   "hash : Hash, key, value"   => "hash[key] = value",
                                   "hash : Hash, key, *values" => "hash[key] = values",
                                 } %}
    # Populates a lazy Unicode lookup table entry without triggering GC interruption.
    @[NoInline]
    private def self.put({{signature.id}}) : Nil
      Awsm::Bindings::Runtime.uninterrupted { {{statement.id}} }
    end
  {% end %}
end
