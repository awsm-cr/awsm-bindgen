require "spec"

# `crystal spec -Dmt` spreads the fibers of the specs over several threads.
{% if flag?(:mt) %}
  Fiber::ExecutionContext.default.resize(4)
{% end %}

require "../src/awsm-bindgen"
require "../src/bindings"

# Generates bindings while the program is compiled. In its own specs, the shard
# cannot be required by its name.
macro bindings(path, world, dependency = nil)
  {{ run("../src/cli", path, "--world=#{world.id}", dependency ? "--dependency=#{dependency.id}" : "--features=").stringify.gsub(/require "awsm-bindgen\/bindings"/, "").id }}
end
