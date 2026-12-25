require "awsm-wit"

# WebAssembly in pure Crystal, made of the shards at https://github.com/awsm-cr.
module Awsm
  # Generates typed Crystal bindings from a WIT world: for hosts of WebAssembly
  # components that are written for it, and for writing such components in Crystal.
  #
  # ```
  # world = Awsm::Component::WIT.load("wit").world("app")
  # File.write("src/app.cr", Awsm::Bindgen.generate(world))
  # File.write("guest/app.cr", Awsm::Bindgen.generate(world, guest: true))
  # ```
  #
  # The generated code requires `awsm-bindgen/bindings` or `awsm-bindgen/guest`,
  # which do not load the generator.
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
require "./awsm/bindgen/generator"
require "./awsm/bindgen/host/types"
require "./awsm/bindgen/host/definitions"
require "./awsm/bindgen/host/imports"
require "./awsm/bindgen/host/exports"
require "./awsm/bindgen/host/generator"
require "./awsm/bindgen/guest/layouts"
require "./awsm/bindgen/guest/types"
require "./awsm/bindgen/guest/flat"
require "./awsm/bindgen/guest/values"
require "./awsm/bindgen/guest/library"
require "./awsm/bindgen/guest/endpoints"
require "./awsm/bindgen/guest/definitions"
require "./awsm/bindgen/guest/imports"
require "./awsm/bindgen/guest/exports"
require "./awsm/bindgen/guest/generator"
