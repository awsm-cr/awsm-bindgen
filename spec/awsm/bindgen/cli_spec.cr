require "file_utils"
require "../../spec_helper"
require "../../../src/awsm/bindgen/cli"

private def run(*args : String) : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Awsm::Bindgen::CLI.run(args.to_a, stdout, stderr)
  {status, stdout.to_s, stderr.to_s}
end

private def with_files(files : Hash(String, String), & : String ->) : Nil
  directory = File.tempname("awsm-bindgen")
  files.each do |name, content|
    path = File.join(directory, name)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, content)
  end
  yield directory
ensure
  FileUtils.rm_rf(directory) if directory
end

describe Awsm::Bindgen::CLI do
  it "prints bindings, or writes them to a file" do
    with_files({"app.wit" => "package a:b; world one {} world two {}"}) do |directory|
      status, output, errors = run("--world=two", "--module=Second", "#{directory}/app.wit")
      {status, errors}.should eq({0, ""})
      output.should contain "module Second"

      status, printed, _ = run("-w", "two", "-m", "Second", "-o", "#{directory}/two.cr", directory)
      {status, printed}.should eq({0, ""})
      File.read("#{directory}/two.cr").should eq output
    end
  end

  it "finds dependencies and selects features" do
    files = {
      "app/app.wit" => "package a:b; world w { import x:y/z; @unstable(feature = more) export run: func(); }",
      "z.wit"       => "package x:y; interface z { f: func(); }",
    }
    with_files(files) do |directory|
      run("#{directory}/app")[2].should contain "package `x:y` is not known"
      run("-d", "#{directory}/z.wit", "#{directory}/app")[1].should_not contain "def run"
      run("-d", "#{directory}/z.wit", "--features=other,more", "#{directory}/app")[1].should contain "def run"
    end
  end

  it "generates bindings for either side" do
    with_files({"app.wit" => "package a:b; world w { export run: func(); }"}) do |directory|
      run(directory)[1].should contain "require \"awsm-bindgen/bindings\""
      run("-g", directory)[1].should contain "require \"awsm-bindgen/guest\""
      run("--guest", directory)[1].should eq run("-g", directory)[1]
    end
  end

  it "reads the world of a component" do
    run("spec/guests/caller.wasm")[1].should contain "class PassedOn"
  end

  it "explains itself" do
    status, output, _ = run("--help")
    status.should eq 0
    output.should contain "--module=NAME"
  end

  it "escapes what could control a terminal" do
    with_files({"app.wit" => "package a:b; world \e]0;title\a {}"}) do |directory|
      errors = run(directory)[2]
      errors.should_not contain '\e'
      errors.chars.none? { |char| char.control? && char != '\n' }.should be_true
    end
  end

  it "reports errors" do
    with_files({"app.wit" => "package a:b; world w {"}) do |directory|
      {
        run("--features=")                          => "expected one path",
        run("a", "b")                               => "expected one path",
        run("--nothing")                            => "Invalid option: --nothing",
        run("#{directory}/app.wit")                 => "app.wit:1:23",
        run("#{directory}/missing.wit")             => "missing.wit",
        run("-m", "app", "spec/guests/caller.wasm") => "invalid module name",
      }.each do |(status, output, errors), message|
        {status, output}.should eq({1, ""})
        errors.should start_with "awsm-bindgen: "
        errors.should contain message
      end
    end
  end
end
