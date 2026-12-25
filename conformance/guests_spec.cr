# The specs of the bindings with guests that are written in Crystal: the
# components `caller.wasm` and `implementer.wasm` in the directory AWSM_GUESTS,
# which `guests.py` makes. They import WASI, which Crystal's standard library uses.
# The composed component there is called through bindings, too.
require "awsm-wasi"
require "../spec/awsm/bindings/guests"

bindings "conformance/guests/wit", world: "driver", dependency: "spec/guests/wit"

raise "AWSM_GUESTS must name the directory with the guests" unless ENV["AWSM_GUESTS"]?

Guests.environment = ->(linker : Awsm::Component::Linker, store : Awsm::Component::Store) do
  Awsm::WASI::Preview2.link(linker)
  config = Awsm::WASI::Config.new
  config.stderr = STDERR
  store.attach(Awsm::WASI::Host.new(config))
  nil
end

require "../spec/awsm/bindings/guests_spec"
require "../spec/awsm/bindings/streams_spec"

describe "composed guests" do
  it "pass edge values of every type to each other" do
    linker = Awsm::Component::Linker.new
    store = Awsm::Component::Store.new
    Guests.environment.call(linker, store)
    composed = Awsm::Component.load(File.read("#{Guests::DIRECTORY}/composed.wasm").to_slice)
    Driver.instantiate(store, linker, composed).check.should eq({ENV["CHECKS"].to_u32, [] of String})
  end
end
