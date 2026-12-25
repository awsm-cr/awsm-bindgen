require "awsm-wit"

# WebAssembly in pure Crystal, made of the shards at https://github.com/awsm-cr.
module Awsm
  # Generates typed Crystal bindings for hosts of WebAssembly components, from the
  # WIT world that the components are written for.
  #
  # ```
  # world = Awsm::Component::WIT.load("wit").world("app")
  # File.write("src/app.cr", Awsm::Bindgen.generate(world))
  # ```
  #
  # The generated code requires `awsm-bindgen/bindings`, which does not load the
  # generator.
  module Bindgen
  end
end

require "./awsm/bindgen/names"
require "./awsm/bindgen/scope"
require "./awsm/bindgen/output"
require "./awsm/bindgen/unit"
require "./awsm/bindgen/plan"
require "./awsm/bindgen/types"
require "./awsm/bindgen/definitions"
require "./awsm/bindgen/functions"
require "./awsm/bindgen/imports"
require "./awsm/bindgen/exports"
require "./awsm/bindgen/generator"
