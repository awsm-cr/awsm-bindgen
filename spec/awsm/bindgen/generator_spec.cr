require "../../spec_helper"

private def generate(wit : String, module_name : String? = nil, world : String? = nil) : String
  Awsm::Bindgen.generate(Awsm::Component::WIT.parse(wit).world(world), module_name)
end

# That generated code compiles and works is what `guests_spec.cr` and the program
# in `conformance` are for.
describe Awsm::Bindgen do
  it "names the module after the world, unless told otherwise" do
    generate("package a:b; world my-app {}").should contain "\nmodule MyApp\n"
    generate("package a:b; world my-app {}", "Plugins::App").should contain "\nmodule Plugins::App\n"
    generate("package a:b; world process {}").should contain "\nmodule ProcessWorld\n"
    {"app", "App::", "App; puts 1", "", "App\n"}.each do |name|
      expect_raises(ArgumentError, "invalid module name") { generate("package a:b; world my-app {}", name) }
    end
  end

  it "nests interfaces in modules for their packages" do
    code = generate(<<-WIT)
      package a:b;
      world w {
        import x:y/z@1.0.0;
        import x:y/z@2.0.0-rc.1;
        import plain: interface { f: func(); }
        export x:y/z@1.0.0;
      }
      package x:y@1.0.0 { interface z { f: func(); } }
      package x:y@2.0.0-rc.1 { interface z { f: func(); } }
      WIT
    code.should contain "  module X\n    module YV1_0_0\n      module Z\n"
    code.should contain "    module YV2_0_0_rc_1\n      module Z\n"
    code.should contain "  module Plain\n"
    code.should contain "  module Exports\n    module X\n      module YV1_0_0\n"
    code.should contain "getter z : Exports::X::YV1_0_0::Z"
  end

  it "aligns flags whatever their documentation is" do
    code = generate("package a:b;\ninterface i {\nflags f { a, b, c, d,\n///\nlonger, e }\n}\nworld w { import i; }")
    code.should match /A      =  1\n +B      =  2\n +C      =  4\n +D      =  8\n +Longer = 16\n/
  end

  it "keeps labels from having predicates that are keywords" do
    code = generate("package a:b; interface i { flags f { %as, is-a } enum e { %as, nil } } world w { import i; }")
    code.should match /enum F : UInt32\n +As_  = 1\n +IsA_ = 2\n/
    code.should match /enum E\n +As_\n +Nil_\n/
  end

  it "keeps exported interfaces apart from what an instance needs itself" do
    code = generate("package a:b; interface context { f: func(); } interface untyped { f: func(); } world w { export context; export untyped; }")
    code.should contain "getter context_ : Exports::A::B::Context\n"
    code.should contain "getter untyped_ : Exports::A::B::Untyped\n"
  end

  it "keeps names apart that are the same in Crystal" do
    code = generate(<<-WIT)
      package a:b;
      interface i {
        record host { end: u8, to-s: u8 }
        enum colors { nil, red }
        flags perms { all, read }
        type string-array = list<string>;
        record array { items: list<string> }
        resource file { drop: func(caller: u8, class: u8); }
        initialize: func();
      }
      world w { import i; }
      WIT
    code.should contain "struct Host_\n"
    code.should contain "def initialize(@end_ : UInt8, @to_s_ : UInt8)"
    code.should match /enum Colors\n +Nil_\n +Red\n/
    code.should match /enum Perms : UInt32\n +All_ = 1\n +Read = 2\n/
    code.should contain "alias StringArray = ::Array(String)"
    code.should contain "abstract def drop_(caller : Awsm::Component::Caller, caller_ : UInt8, class_ : UInt8) : Nil"
    code.should contain "abstract def initialize_(caller : Awsm::Component::Caller) : Nil"
  end

  it "calls methods on their object, whatever their parameters are called" do
    world = Awsm::Component::WIT.parse(<<-WIT).world
      package a:b;
      interface i { resource r { m: func(handle: borrow<r>, other: borrow<r>); } }
      world w { import i; export i; }
      WIT
    Awsm::Bindgen.generate(world).should contain %("a:b/i#[method]r.m", handle, handle_.handle, other.handle)
    Awsm::Bindgen.generate(world, guest: true).should contain "(handle, handle_.handle, other.handle)"
  end

  it "refuses types that are small in WIT and enormous in Crystal" do
    types = (1..19).join('\n') { |i| "type t#{i} = tuple<t#{i - 1}, t#{i - 1}>;" }
    world = Awsm::Component::WIT.parse("package a:b; world w { type t0 = u8; #{types} import f: func(x: t19); export g: func(x: t19); }").world
    {true, false}.each do |guest|
      expect_raises(Awsm::Component::WIT::ResolutionError, "too large") { Awsm::Bindgen.generate(world, guest: guest) }
    end
  end

  it "names exported interfaces by their packages if they share a name" do
    code = generate(<<-WIT)
      package a:b;
      world w { export x:y/z; export x:w/z; export other; }
      interface other {}
      package x:y { interface z {} }
      package x:w { interface z {} }
      WIT
    code.should contain "getter x_y_z : Exports::X::Y::Z"
    code.should contain "getter x_w_z : Exports::X::W::Z"
    code.should contain "getter other : Exports::A::B::Other"
  end

  it "leaves external interfaces to others" do
    world = Awsm::Component::WIT.parse(<<-WIT).world
      package a:b;
      world w { import x:y/z@1.0.0; import x:yy/z; }
      package x:y@1.0.0 { interface z { resource r; f: func(); } }
      package x:yy { interface z { resource s; } }
      WIT
    ["x:y", "x:y/z", "x:y/z@1.0.0"].each do |name|
      code = Awsm::Bindgen.generate(world, external: [name])
      code.should contain "alias R = Awsm::Component::Resource"
      code.should contain "module S\n"
      code.should_not contain "module Host"
    end
    Awsm::Bindgen.generate(world, external: ["x"]).should_not contain "module S\n"
    ["x:", "x:y/", "other", "x:y/z@1"].each do |name|
      expect_raises(ArgumentError, "imports nothing of #{name.inspect}") { Awsm::Bindgen.generate(world, external: [name]) }
    end
    expect_raises(ArgumentError, "only bindings for hosts") { Awsm::Bindgen.generate(world, guest: true, external: ["x"]) }
  end

  it "avoids values of the runtime unless handles are passed or the host may wait" do
    code = generate(<<-WIT)
      package a:b;
      interface i {
        resource file;
        type files = list<borrow<file>>;
        variant tree { leaf, files(files) }
        record plain { name: string, sizes: list<option<u32>> }
        direct: func(value: plain) -> result<plain>;
        handles: func(value: tree) -> u32;
        returned: func() -> option<file>;
        failing: func() -> tuple<error-context>;
        slow: async func(value: plain);
      }
      world w { import i; }
      WIT
    code.scan(/\.(direct_func|func|concurrent_func)\("([\w-]+)"/).to_h { |match| {match[2], match[1]} }.should eq({
      "direct" => "direct_func", "handles" => "func", "returned" => "func", "failing" => "func", "slow" => "concurrent_func",
    })
    code.should contain "def self.lift(value : Awsm::Component::DirectValue) : self"
    code[/struct Tree.*?struct Plain/m].should_not contain "DirectValue"
  end

  it "passes documentation on" do
    code = generate(<<-WIT)
      package a:b@1.1.0;
      interface i {
        /// :nodoc: is for Crystal.
        ///
        /// More.
        @since(version = 1.0.0)
        @deprecated(version = 1.1.0)
        f: func();
      }
      world w { import i; }
      WIT
    code.should match /# nodoc: is for Crystal\.\n +#\n +# More\.\n +#\n +# DEPRECATED: since version 1\.1\.0\n +abstract def f/
  end

  it "rejects worlds that components have no names for" do
    expect_raises(Awsm::Component::WIT::ResolutionError, "nested namespaces") { generate("package a:b:c; world w {}") }
  end
end
