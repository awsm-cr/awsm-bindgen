# Puts all of the generated code to use.
#
# Crystal does not check methods that nothing calls. So this implements
# everything that is abstract, links it with a component that has the imports and
# exports of the world, and calls all other methods. Those calls are compiled, but
# do not run, since there are no values to call them with.

# Whether to run the calls, which the compiler cannot foresee.
NEVER = ARGV.includes?("never")

# A value of any type, for calls that do not run.
macro any(type)
  ::Pointer({{ type }}).null.value
end

class Drive
  class_getter linker = Awsm::Component::Linker.new
  class_getter failures = 0

  # Tries the bindings with the component in the file.
  def self.component(name : String, path : String, & : Awsm::Component::Store, Awsm::Component::Linker, Awsm::Component::CompiledComponent ->) : Nil
    yield Awsm::Component::Store.new, @@linker, Awsm::Component.load(File.read(path).to_slice)
  rescue error
    @@failures += 1
    puts "#{name}: #{error.message}"
  ensure
    @@linker = Awsm::Component::Linker.new
  end
end

at_exit { |status| status == 0 && Drive.failures > 0 ? exit(1) : nil }

# Uses everything in the module `root`. The names of what this adds contain
# underscores, which no name from WIT gets.
macro drive(root, name, path)
  drive_within({{ root }})
  Drive.component({{ name }}, {{ path }}) do |store, linker, component|
    instance = {{ root }}.instantiate(store, linker, component)
    instance.drive_all if NEVER
  end
end

macro drive_within(path)
  {% type = path.resolve %}
  {% if type.name.stringify == path.stringify %}
    drive_definition({{ path }})
    {% for name in type.constants %}
      {% if name != "Driven_Implementation" && type.constant(name).is_a?(TypeNode) %}
        drive_within({{ type }}::{{ name }})
      {% end %}
    {% end %}
  {% else %}
    # Another name for a type.
    any({{ type }}) if NEVER
  {% end %}
end

macro drive_definition(path)
  {% type = path.resolve %}
  {% if type.module? && (type.has_constant?("TYPE") || type.name.ends_with?("::Host")) %}
    class {{ type }}::Driven_Implementation
      include {{ type }}

      {% for method in type.methods.select(&.abstract?) %}
        def {{ method.name }}({{ method.args.splat }}) : {{ method.return_type }}
          any({{ method.return_type }})
        end
      {% end %}
    end
    {% if type.has_constant?("TYPE") %}
      {{ type }}::Driven_Implementation.new.as({{ type }}).drop
    {% end %}
  {% elsif type.class? %}
    class {{ type }}
      def drive_all : ::Nil
        {% for method in type.methods %}
          {% if method.visibility == :public && !%w(initialize drive_all).includes?(method.name.stringify) %}
            {{ method.name }}({% for arg in method.args %} any({{ arg.restriction }}), {% end %})
          {% end %}
        {% end %}
      end
    end
    any({{ type }}).drive_all if NEVER
  {% elsif type.class.has_method?(:lift) %}
    if NEVER
      {{ type }}.lift(any(::Awsm::Component::Value?), any(::Awsm::Bindings::Context))
      {{ type }}.lower(any({{ type }}), any(::Awsm::Bindings::Context))
    end
  {% end %}

  {% if type.module? && type.class.has_method?(:link) %}
    {% if type.has_constant?("Host") %}
      {{ type }}.link(Drive.linker, {{ type }}::Host::Driven_Implementation.new)
    {% else %}
      {{ type }}.link(Drive.linker)
    {% end %}
  {% end %}
end
