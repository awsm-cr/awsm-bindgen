# Calls a function of `network.wasm` in awsm and prints what it returns: `check` with the
# arguments after the name of the file, or `check-now` without any. `forbidden` allows
# nothing. `network.cr` uses this.
require "awsm-wasi"
require "./generated/network"

linker = Awsm::Component::Linker.new
Awsm::WASI::Preview2.link(linker)
Awsm::WASI::Preview3.link(linker)
config = Awsm::WASI::Config.new
config.stderr = STDERR
unless ARGV.includes?("forbidden")
  config.tcp = VSock::TCP.system
  config.udp = VSock::UDP.system
end
store = Awsm::Component::Store.new
store.attach(Awsm::WASI::Host.new(config))
instance = Network.instantiate(store, linker, Awsm::Component.load(File.read(ARGV[0]).to_slice))
(ARGV[1]? == "now" ? instance.check_now : instance.check(ARGV[1..])).each { |line| puts line }
