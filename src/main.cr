require "./awsm/bindgen/cli"
require "./awsm/bindgen/build"

exit(ARGV.first? == "build" ? Awsm::Bindgen::BuildCLI.run(ARGV.skip(1)) : Awsm::Bindgen::CLI.run(ARGV))
