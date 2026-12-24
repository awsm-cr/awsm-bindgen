module Awsm::Bindgen
  # Raised when code generation fails due to invalid options, missing worlds,
  # or unsupported WIT constructs.
  #
  # ```
  # begin
  #   Awsm::Bindgen.generate("interface demo {}", Awsm::Bindgen::Options.new(world: "missing"))
  # rescue ex : Awsm::Bindgen::Error
  #   puts ex.message
  # end
  # ```
  class Error < Exception
  end
end
