# Puts all of the code generated for guests to use, as driver.cr does for hosts.
#
# This implements everything that is abstract and exports it, and calls all other
# methods. It runs nothing: the calls are compiled because the compiler cannot
# foresee that.

# Whether to run the calls.
NEVER = ARGV.includes?("never")

# A value of any type, for calls that do not run.
macro any(type)
  ::Pointer({{ type }}).null.value
end

macro drive(path)
  {% type = path.resolve %}
  {% if type.name.stringify == path.stringify %}
    drive_definition({{ path }})
    {% for name in type.constants %}
      {% if !%w(Driven_Implementation Imports Builtins).includes?(name.stringify) && type.constant(name).is_a?(TypeNode) %}
        drive({{ type }}::{{ name }})
      {% end %}
    {% end %}
  {% else %}
    # Another name for a type.
    any({{ type }}) if NEVER
  {% end %}
end

macro drive_definition(path)
  {% type = path.resolve %}
  # An interface can have the name, too.
  {% guest = type.name.ends_with?("::Guest") && parse_type(type.name.stringify.gsub(/::Guest$/, "")).resolve.class.has_method?("implement") %}
  {% if guest || type.module? && type.methods.any?(&.abstract?) %}
    class {{ type }}::Driven_Implementation
      include {{ type }}

      {% for method in type.methods.select(&.abstract?) %}
        def {{ method.name }}({{ method.args.splat }}) : {{ method.return_type }}
          any({{ method.return_type }})
        end
      {% end %}
    end
    {% if guest %}
      {{ type.name.stringify.gsub(/::Guest$/, "").id }}.implement({{ type }}::Driven_Implementation.new)
    {% else %}
      {{ type }}::Driven_Implementation.new.as({{ type }}).drop
    {% end %}
  {% elsif type.module? %}
    module {{ type }}
      def self.drive_all : ::Nil
        {% for method in type.class.methods %}
          {% if method.visibility == :public && method.name != "drive_all" && !(type.class.has_method?("implement") && %w(implement guest).includes?(method.name.stringify)) %}
            {{ method.name }}({% for arg in method.args %} any({{ arg.restriction }}), {% end %})
          {% end %}
        {% end %}
      end
    end
    {{ type }}.drive_all if NEVER
  {% elsif type.class? || type.struct? || type < Enum %}
    {{ type < Enum ? "enum".id : (type.struct? ? "struct".id : "class".id) }} {{ type }}
      def drive_all : ::Nil
        {% for method in type.methods %}
          {% if method.visibility == :public && !%w(initialize drive_all).includes?(method.name.stringify) %}
            {{ method.name }}({% for arg in method.args %} any({{ arg.restriction }}), {% end %})
          {% end %}
        {% end %}
      end
    end
    any({{ type }}).drive_all if NEVER
  {% end %}
end
