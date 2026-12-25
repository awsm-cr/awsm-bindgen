# Builds the guests for the specs, which are kept in the repository:
#
#     crystal run spec/guests/build.cr
#
# Another directory than this one can be given as argument. Needs Rust with the target
# wasm32-unknown-unknown, and wasm-tools, on PATH or as WASM_TOOLS.
require "awsm-ast/conformance/driver"

target = ARGV[0]? || __DIR__
Dir.mkdir_p(target)
tools = Driver.tool("WASM_TOOLS", "wasm-tools")
sysroot = Driver.run!("rustc", %w(--print sysroot)).output.strip
cargo = ENV["CARGO_HOME"]?.presence || Path.home.join(".cargo")
# Paths of this machine must not get into the components.
paths = {cargo => "cargo", sysroot => "rust", __DIR__ => "guests"}
flags = paths.join(' ') { |path, name| "--remap-path-prefix=#{path}=#{name}" }
%w(caller implementer).each do |world|
  Driver.run!("cargo", ["build", "--quiet", "--locked", "--release", "--target", "wasm32-unknown-unknown", "--features", world], env: {"RUSTFLAGS" => flags}, chdir: __DIR__)
  core = File.join(__DIR__, "target", "wasm32-unknown-unknown", "release", "guests.wasm")
  Driver.run!(tools, ["component", "new", core, "-o", File.join(target, "#{world}.wasm")])
end
