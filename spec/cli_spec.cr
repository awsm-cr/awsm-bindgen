require "./spec_helper"
require "file_utils"

describe Awsm::Bindgen::CLI do
  it "prints help and version cleanly" do
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Awsm::Bindgen::CLI.run(["--help"], stdout: stdout, stderr: stderr).should eq(0)
    stdout.to_s.should contain("Usage: awsm-bindgen")

    stdout.clear
    Awsm::Bindgen::CLI.run(["--version"], stdout: stdout, stderr: stderr).should eq(0)
    stdout.to_s.should contain(Awsm::Bindgen::VERSION)
  end

  it "returns non-zero on missing arguments or missing files" do
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Awsm::Bindgen::CLI.run([] of String, stdout: stdout, stderr: stderr).should eq(1)
    stderr.to_s.should contain("missing input WIT file")

    stderr.clear
    Awsm::Bindgen::CLI.run(["/nonexistent/path.wit"], stdout: stdout, stderr: stderr).should eq(1)
    stderr.to_s.should contain("file not found")
  end

  it "generates bindings to stdout, single file, and multi-file directory" do
    tmp_dir = File.join(Dir.tempdir, "awsm-bindgen-cli-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(tmp_dir)
    begin
      wit_path = File.join(tmp_dir, "demo.wit")
      File.write(wit_path, <<-WIT)
        interface greet {
          hello: func(name: string) -> string;
        }
      WIT

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Awsm::Bindgen::CLI.run(["--module", "CliDemo", "--guest-only", wit_path], stdout: stdout, stderr: stderr)
      code.should eq(0)
      assert_valid_crystal(stdout.to_s)
      stdout.to_s.should contain("module CliDemo")
      stdout.to_s.should contain("class Guest")
      stdout.to_s.should_not contain("module Host")

      out_file = File.join(tmp_dir, "out", "bindings.cr")
      code = Awsm::Bindgen::CLI.run(["--host-only", "--no-docs", "-o", out_file, wit_path], stdout: stdout, stderr: stderr)
      code.should eq(0)
      File.exists?(out_file).should be_true
      assert_valid_crystal(File.read(out_file))

      multi_dir = File.join(tmp_dir, "multi")
      code = Awsm::Bindgen::CLI.run(["--multi-file", "-o", multi_dir, wit_path], stdout: stdout, stderr: stderr)
      code.should eq(0)
      File.exists?(File.join(multi_dir, "greet.cr")).should be_true
      assert_valid_crystal(File.read(File.join(multi_dir, "greet.cr")))
    ensure
      FileUtils.rm_rf(tmp_dir)
    end
  end
end
