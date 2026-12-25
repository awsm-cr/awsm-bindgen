require "awsm-wasi"
require "../../spec_helper"

bindings "spec/awsm/bindings/external.wit", world: "logger", external: "wasi"

private class LogHost
  include Logger::A::B::Log::Host

  getter attached = [] of Awsm::Component::Representation

  def attach(caller : Awsm::Component::Caller, to : Awsm::Component::Resource) : Nil
    @attached << to.rep
  end
end

describe "bindings with external interfaces" do
  it "share resources with what implements those" do
    linker = Awsm::Component::Linker.new
    Awsm::WASI::Preview2.link(linker)
    Logger.link(linker)
    log = LogHost.new
    Logger::A::B::Log.link(linker, log)
    store = Awsm::Component::Store.new
    wasi = store.attach(Awsm::WASI::Host.new(Awsm::WASI::Config.new))
    logger = Logger.instantiate(store, linker, Awsm::Component.load(Awsm::Component::Text::Parser.parse(File.read("#{__DIR__}/external.wat"))))

    output = IO::Memory.new
    stream = Awsm::WASI::Preview2.output_stream(wasi, output)
    object = stream.rep
    logger.attach(stream)
    stream.live?.should be_true
    logger.report(stream)
    stream.live?.should be_false
    log.attached.should eq [object, object]
    output.to_s.should eq "report"
  end

  it "need those in the linker first" do
    expect_raises(Awsm::Component::LinkError, "`wasi:io/streams@0.2.0` with the resource `output-stream` has to be in the linker") do
      Logger::A::B::Log.link(Awsm::Component::Linker.new, LogHost.new)
    end
  end
end
