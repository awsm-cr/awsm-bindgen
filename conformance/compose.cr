# Connects components: `compose OUTPUT COMPONENT PROVIDER...` gives the first one
# what the others export.
require "awsm-compose"

output, component, *providers = ARGV.map { |path| path }
providers = providers.map { |path| File.read(path).to_slice }
File.write(output, Awsm::Compose.plug(File.read(component).to_slice, providers))
