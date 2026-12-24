require "./awsm-bindgen"
require "./awsm/bindgen/cli"

exit Awsm::Bindgen::CLI.run(ARGV)
