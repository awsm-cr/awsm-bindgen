require "./spec_helper"
require "file_utils"

describe Awsm::Bindgen::Generator do
  it "generates syntax-valid Crystal for records, enums, flags, variants, aliases, and functions" do
    wit = <<-WIT
      package example:demo@0.1.0;

      interface types {
        type user-id = u64;

        record person {
          id: user-id,
          name: string,
          %type: string,
          nickname: option<string>,
          tags: list<string>,
          avatar: list<u8>,
          coords: tuple<f64, f64>,
        }

        enum http-status {
          ok,
          not-found,
          internal-server-error,
        }

        flags permissions {
          read,
          write,
          execute,
        }

        variant outcome {
          empty,
          text(string),
          code(u32),
        }

        get-person: func(id: user-id) -> result<person, string>;
        check-perms: func(p: permissions, status: http-status) -> bool;
        describe: func(o: outcome) -> string;
      }
    WIT

    code = Awsm::Bindgen.generate(wit)
    assert_valid_crystal(code)

    code.should contain("module Example::Demo")
    code.should contain("module Types")
    code.should contain("alias UserId = UInt64")
    code.should contain("struct Person")
    code.should contain("getter type_ : String")
    code.should contain("getter avatar : Bytes")
    code.should contain("getter coords : {Float64, Float64}")
    code.should contain("enum HttpStatus : UInt32")
    code.should contain("NOT_FOUND = 1")
    code.should contain("@[Flags]")
    code.should contain("enum Permissions : UInt32")
    code.should contain("EXECUTE = 4")
    code.should contain("abstract struct Outcome")
    code.should contain("struct Empty < Outcome")
    code.should contain("struct Text < Outcome")
    code.should contain("module Host")
    code.should contain("class Guest")
  end

  it "generates syntax-valid Crystal for resources and WASI 0.3 async types" do
    wit = <<-WIT
      interface io {
        resource file-handle {
          constructor(path: string);
          read: func(max-bytes: u32) -> list<u8>;
          open-readonly: static func(path: string) -> file-handle;
        }

        pipe: func(input: stream<u8>) -> future<result<u64, error-context>>;
        transfer: func(src: borrow<file-handle>) -> own<file-handle>;
      }
    WIT

    code = Awsm::Bindgen.generate(wit, Awsm::Bindgen::Options.new(module_name: "WasiIo"))
    assert_valid_crystal(code)

    code.should contain("module WasiIo")
    code.should contain("class FileHandle")
    code.should contain("def self.create(invoker : Awsm::Bindgen::Invoker, path : String) : self")
    code.should contain("def read(max_bytes : UInt32) : Bytes")
    code.should contain("def self.open_readonly(invoker : Awsm::Bindgen::Invoker, path : String) : FileHandle")
    code.should contain("def drop : Nil")
    code.should contain("Awsm::Bindgen::StreamHandle(UInt8)")
    code.should contain("Awsm::Bindgen::FutureHandle(Awsm::Bindgen::Result(UInt64, Awsm::Bindgen::ErrorContextHandle))")
  end

  it "handles worlds, target world filtering, host-only, guest-only, and no-docs options" do
    wit = <<-WIT
      interface logger {
        log: func(msg: string);
      }

      interface unused {
        noop: func();
      }

      world app {
        import logger;
        export run: func(name: string) -> string;
      }
    WIT

    code = Awsm::Bindgen.generate(
      wit,
      Awsm::Bindgen::Options.new(
        world: "app",
        generate_host: true,
        generate_guest: false,
        include_docs: false,
      )
    )
    assert_valid_crystal(code)
    code.should contain("module Logger")
    code.should contain("module Host")
    code.should_not contain("module Unused")
    code.should_not contain("class Guest")

    guest_only = Awsm::Bindgen.generate(
      wit,
      Awsm::Bindgen::Options.new(world: "app", generate_host: false, generate_guest: true)
    )
    assert_valid_crystal(guest_only)
    guest_only.should contain("class Guest")
    guest_only.should_not contain("module Host")

    expect_raises(Awsm::Bindgen::Error, /not found/) do
      Awsm::Bindgen.generate(wit, Awsm::Bindgen::Options.new(world: "nonexistent"))
    end
  end

  it "generates multiple files in memory and on disk via generate_files" do
    wit = <<-WIT
      interface alpha {
        ping: func() -> string;
      }

      interface beta {
        pong: func(n: u32) -> u32;
      }
    WIT

    files = Awsm::Bindgen.generate_files(wit)
    files.keys.sort.should eq(["alpha.cr", "beta.cr"])
    files.each_value { |src| assert_valid_crystal(src) }

    tmp_dir = File.join(Dir.tempdir, "awsm-bindgen-spec-#{Random.rand(1_000_000)}")
    begin
      written = Awsm::Bindgen.generate_files(wit, tmp_dir)
      written.size.should eq(2)
      written.each do |path|
        File.exists?(path).should be_true
        assert_valid_crystal(File.read(path))
      end
    ensure
      FileUtils.rm_rf(tmp_dir)
    end
  end

  it "compiles and executes generated bindings end-to-end" do
    wit = <<-WIT
      package test:e2e@0.1.0;

      interface greeter {
        type user-id = u64;

        record user {
          id: user-id,
          name: string,
          %type: string,
          tags: list<string>,
          raw: list<u8>,
          note: option<string>,
          pair: tuple<s32, bool>,
        }

        enum role {
          guest,
          admin,
        }

        flags access {
          read,
          write,
        }

        variant reply {
          empty,
          message(string),
        }

        greet: func(u: user, r: role, a: access) -> result<reply, string>;
      }
    WIT

    generated = Awsm::Bindgen.generate(wit)
    assert_valid_crystal(generated)

    tmp_dir = File.join(Dir.tempdir, "awsm-bindgen-e2e-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(tmp_dir)
    begin
      shard_root = File.expand_path("..", __DIR__)
      bindings_path = File.join(tmp_dir, "bindings.cr")
      driver_path = File.join(tmp_dir, "driver.cr")

      File.write(bindings_path, generated)
      File.write(driver_path, <<-CRYSTAL)
        require "./bindings"

        class MyGreeterHost
          include Test::E2e::Greeter::Host

          def greet(
            u : Test::E2e::Greeter::User,
            r : Test::E2e::Greeter::Role,
            a : Test::E2e::Greeter::Access,
          ) : Awsm::Bindgen::Result(Test::E2e::Greeter::Reply, String)
            if r.admin? && a.write?
              Awsm::Bindgen::Result(Test::E2e::Greeter::Reply, String).ok(
                Test::E2e::Greeter::Reply.message("Hello \#{u.name} (\#{u.id}, \#{u.type_}, \#{u.raw.size}, \#{u.pair[0]})")
              )
            else
              Awsm::Bindgen::Result(Test::E2e::Greeter::Reply, String).err("denied")
            end
          end
        end

        registry = Awsm::Bindgen::HostRegistry.new
        MyGreeterHost.new.register_host_functions(registry)
        guest = Test::E2e::Greeter::Guest.new(registry)

        user = Test::E2e::Greeter::User.new(
          id: 7_u64,
          name: "Ada",
          type_: "human",
          tags: ["core"],
          raw: Bytes[1, 2, 3],
          note: "hi",
          pair: {99, true},
        )

        ok_res = guest.greet(user, Test::E2e::Greeter::Role::ADMIN, Test::E2e::Greeter::Access::READ | Test::E2e::Greeter::Access::WRITE)
        reply = ok_res.unwrap.as(Test::E2e::Greeter::Reply::Message)
        raise "unexpected reply: \#{reply.value}" unless reply.value == "Hello Ada (7, human, 3, 99)"

        err_res = guest.greet(user, Test::E2e::Greeter::Role::GUEST, Test::E2e::Greeter::Access::READ)
        raise "unexpected err: \#{err_res.unwrap_err}" unless err_res.unwrap_err == "denied"

        puts "E2E_OK"
      CRYSTAL

      default_path = `crystal env CRYSTAL_PATH`.strip
      output = IO::Memory.new
      err = IO::Memory.new
      status = Process.run(
        "crystal",
        ["run", "--link-flags=-fuse-ld=ld", driver_path],
        chdir: shard_root,
        env: {"CRYSTAL_PATH" => "#{shard_root}/src:#{shard_root}/lib:#{default_path}"},
        output: output,
        error: err,
      )
      status.success?.should be_true, "E2E compilation/run failed:\n#{err}"
      output.to_s.strip.should eq("E2E_OK")
    ensure
      FileUtils.rm_rf(tmp_dir)
    end
  end
end
