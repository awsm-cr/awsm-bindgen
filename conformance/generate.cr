# Generates bindings for every world of the packages listed on standard input,
# into the directory given as argument: for hosts, or for guests if a second
# argument says `guest`.
#
# Input lines have a name and the path of a package, separated by a tab. Output
# lines have the name, the name of the world, and that of the generated module and
# file. A line without the latter has an error message instead of the world.
require "../src/awsm-bindgen"

directory = Path[ARGV[0]]
guest = ARGV[1]? == "guest"
count = 0
STDIN.each_line do |line|
  name, path = line.split('\t')
  begin
    resolution = Awsm::Component::WIT.load(path, features: nil)
    resolution.root.worlds.each_value do |world|
      module_name = "World#{count += 1}"
      File.write(directory / "#{module_name}.cr", Awsm::Bindgen.generate(world, module_name, guest: guest))
      puts "#{name}\t#{world.name}\t#{module_name}"
    end
  rescue error
    puts "#{name}\t#{error.message.to_s.gsub(/\s+/, " ")}"
  end
end
