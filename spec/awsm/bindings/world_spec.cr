require "../../spec_helper"

bindings "spec/awsm/bindings/checked.wit", world: "checked"

private class CheckedHost
  include Checked::Host

  def get(caller : Awsm::Component::Caller, name : String) : UInt32
    name.bytesize.to_u32
  end
end

private class CheckedFile
  include Checked::Test::Checked::Files::File
end

# Instantiates a component which exports `run` with the given parameters, and
# imports `get` with the given result.
private def checked(params : String, get : String = "u32", interface : String = "test:checked/files@1.0.0", name : String = "run") : Checked::Instance
  component = Awsm::Component.load(Awsm::Component::Text::Parser.parse(<<-WAT))
    (component
      (import "#{interface}" (instance $files
        (export "file" (type $file (sub resource)))
        (type $entry (record (field "name" string)))
        (export "entry" (type (eq $entry)))))
      (import "get" (func $get (param "name" string) (result #{get})))
      (alias export $files "file" (type $file))
      (alias export $files "entry" (type $entry))
      (core func $drop (canon resource.drop $file))
      (core module $Run
        (import "" "drop" (func $drop (param i32)))
        (memory (export "memory") 1)
        (func (export "realloc") (param i32 i32 i32 i32) (result i32) (i32.const 64))
        (func (export "run") (param i32 i32 i32) (result i32)
          (call $drop (local.get 0))
          (local.get 2)))
      (core instance $run (instantiate $Run (with "" (instance (export "drop" (func $drop))))))
      (alias core export $run "memory" (core memory $memory))
      (alias core export $run "realloc" (core func $realloc))
      (func $run (param "file" (borrow $file)) #{params} (result u32)
        (canon lift (core func $run "run") (memory $memory) (realloc $realloc)))
      (export "#{name}" (func $run)))
    WAT
  linker = Awsm::Component::Linker.new
  Checked.link(linker, CheckedHost.new)
  Checked::Test::Checked::Files.link(linker)
  Checked.instantiate(Awsm::Component::Store.new, linker, component)
end

describe "instantiation" do
  it "accepts components for the world, also of other compatible versions" do
    entry = Checked::Entry.new("four")
    checked(%((param "entry" $entry))).run(CheckedFile.new, entry).should eq 4
    checked(%((param "entry" $entry)), interface: "test:checked/files@1.2.0").run(CheckedFile.new, entry).should eq 4
  end

  it "gives access to what the bindings do not know" do
    checked(%((param "entry" $entry))).untyped.exports.keys.should eq ["run"]
  end

  it "rejects components for other worlds" do
    {
      -> { checked(%((param "entry" string))) }                     => "export `run`: type mismatch in function parameter `entry`",
      -> { checked(%((param "other" $entry))) }                     => "expected parameter named `entry`",
      -> { checked(%((param "entry" $entry)), name: "start") }      => "the component does not export `run`",
      -> { checked(%((param "entry" $entry)), get: "s32") }         => "import `get`: type mismatch with result type",
      -> { checked(%((param "entry" $entry)), interface: "a:b/c") } => "type mismatch in function parameter `file`",
    }.each do |instantiate, message|
      expect_raises(Awsm::Component::LinkError, message) { instantiate.call }
    end
  end
end
