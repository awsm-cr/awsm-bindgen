# The specs of the bindings with guests that are written in Crystal: the
# components `caller.wasm` and `implementer.wasm` in the directory AWSM_GUESTS,
# which `guests.py` makes. They import WASI, which Crystal's standard library uses.
# The composed component there is called through bindings, too.
require "awsm-wasi"
require "../spec/awsm/bindings/guests"

bindings "conformance/guests/wit", world: "driver", dependency: "spec/guests/wit"
bindings "conformance/guests/wit", world: "boss", dependency: "spec/guests/wit"

raise "AWSM_GUESTS must name the directory with the guests" unless ENV["AWSM_GUESTS"]?

Guests.environment = ->(linker : Awsm::Component::Linker, store : Awsm::Component::Store) do
  Awsm::WASI::Preview2.link(linker)
  # Fibers of asynchronous functions sleep by means of this.
  Awsm::WASI::Preview3.link(linker)
  config = Awsm::WASI::Config.new
  config.stderr = STDERR
  store.attach(Awsm::WASI::Host.new(config))
  nil
end

require "../spec/awsm/bindings/guests_spec"
require "../spec/awsm/bindings/streams_spec"

# Instantiates a composed component by the given block, and compares the results of
# its checks.
private def check(name : String, count : String, &) : Nil
  linker = Awsm::Component::Linker.new
  store = Awsm::Component::Store.new
  Guests.environment.call(linker, store)
  composed = Awsm::Component.load(File.read("#{Guests::DIRECTORY}/#{name}.wasm").to_slice)
  instance = yield store, linker, composed
  instance.check.should eq({ENV[count].to_u32, [] of String})
end

describe "composed guests" do
  it "pass edge values of every type to each other" do
    check("composed", "CHECKS") { |store, linker, composed| Driver.instantiate(store, linker, composed) }
  end

  it "use fibers, exceptions and garbage collection" do
    check("crew", "CREW_CHECKS") { |store, linker, composed| Boss.instantiate(store, linker, composed) }
  end
end
