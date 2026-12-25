require "spec"
require "../src/awsm-bindgen"
require "../src/bindings"

# Generates bindings while the program is compiled. In its own specs, the shard
# cannot be required by its name.
macro bindings(path, world)
  {{ run("../src/cli", path, "--world=#{world.id}").stringify.gsub(/require "awsm-bindgen\/bindings"/, "").id }}
end
