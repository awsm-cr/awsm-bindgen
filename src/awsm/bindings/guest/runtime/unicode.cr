# :nodoc:
module Unicode
  # :nodoc:
  # The first call allocates a table. Many functions look for spaces in loops, and
  # should not be prepared for garbage collections because of that.
  @[NoInline]
  def self.whitespace?(char : Char) : Bool
    Awsm::Bindings::Runtime.uninterrupted { previous_def }
  end
end
