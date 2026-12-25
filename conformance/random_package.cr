# Makes random WIT packages whose names are chosen to break generated code.
require "awsm-ast/conformance/driver"

# Picks names that WIT allows together, which ignores case and hyphens.
class RandomNames
  KEYWORDS = %w(abstract alias annotation as asm begin break case class def do else elsif end ensure enum extend false for
    fun if in include instance-sizeof is-a lib macro module next nil nil-q of offsetof out pointerof private protected require
    rescue responds-to return select self sizeof struct super then true type typeof uninitialized union unless until verbatim
    when while with yield)

  # Methods that objects or generated code have.
  METHODS = %w(allocate argv at-exit call caller clone crystal-type-id drop dup each equals finalize fetch gets hash implement
    initialize inspect instance itself lift link loop lower main name new not object-id p pp print puts raise same send size
    sleep spawn tap to-json to-s to-u32 to-unsafe try unsafe-as value values method-missing inherited included)

  CONSTANTS = %w(array awsm bindings bool builtins bytes channel char component context crystal deque enumerable error
    exception exports fiber file flags float32 function future gc guest handle hash-map host i-o implementation imports
    indexable int32 interface iterator kernel list lib-c none nothing object option own pointer proc process programme random
    reference regex resource result set slice static-array stream string struct-type symbol system time tuple type-node uint8
    union-type value-type wasi)

  # What generated code calls its variables.
  LOCALS = %w(a address arg arg0 args argument block buffer bytes-size component-instance count data element func i index
    input io item items length linker lowered memory offset output param params pointer-of ptr rep results ret self-value
    state store target temp tmp type-name value0 variant world x)

  NEARLY = %w(foo-bar foobar fo-obar FOO-bar foo-BAR f-oo-bar foo-b-ar foo1-bar foo1bar a-b ab A-b-c abc x-y-z xyz X-y)

  def initialize(@random : Random)
    @used = Set(String).new
  end

  def next : String
    loop do
      name = {KEYWORDS, METHODS, CONSTANTS, LOCALS, NEARLY}.sample(@random).sample(@random)
      name += "-#{{KEYWORDS, METHODS, CONSTANTS, LOCALS}.sample(@random).sample(@random)}" if @random.rand < 0.15
      name = name.upcase if @random.rand < 0.05
      return "%#{name}" if take(name)
    end
  end

  # Whether *name* was free. It is not any more.
  def take(name : String) : Bool
    @used.add?(name.downcase.delete("-%"))
  end
end

class RandomPackage
  DOCUMENTATION = ["ends */ here", "\#{raise %(interpolated)}", "{% raise %(macro) %}", "{{ system(%(true)) }}", "\\",
                   "\\n end; end; raise 1", "`backticks` and ``` fences", %("""), "'", "# :nodoc:", ":nodoc:", ":ditto:", ":inherit:",
                   "ends with a backslash \\", "é \u4e2d \u{1f600}", "tab\there", "%(", "<<-HERE", "__END__",
                   "@[Link(ldflags: %(x))]", "    indented", ""]
  PRIMITIVES = %w(bool u8 s8 u16 s16 u32 s32 u64 s64 f32 f64 char string error-context)

  enum Kind
    Value
    Resource
    Borrow
  end

  # A type that definitions can use.
  record Type, name : String, kind : Kind = Kind::Value

  getter text : String

  # The same *number* always makes the same package.
  def initialize(number : Int32)
    @random = Driver.random("package", number).as(Random)
    @interfaces = {} of String => Array(Type)
    names = RandomNames.new(@random)
    # Names of packages are lower case.
    package = RandomNames.new(@random)
    lines = ["package #{package.next.downcase}:#{package.next.downcase}#{pick("", "@1.2.3", "@0.1.0-rc.1")};"]
    times(1, 3) do
      name = names.next
      text, types = interface(name)
      lines << text
      @interfaces[name] = types
    end
    times(1, 2) { lines << world(names.next) }
    @text = lines.join('\n')
  end

  private def pick(*choices)
    choices.sample(@random)
  end

  private def chance(probability : Float64) : Bool
    @random.rand < probability
  end

  private def times(least : Int32, most : Int32, & : -> T) : Array(T) forall T
    Array.new(@random.rand(least..most)) { yield }
  end

  private def documentation : String
    return "" if chance(0.7)
    return "/** #{DOCUMENTATION.reject(&.includes?("*/")).sample(@random)} */\n" if chance(0.3)
    times(1, 3) { "/// #{DOCUMENTATION.sample(@random)}\n" }.join
  end

  # A type that streams can have. wasm-tools does not take `char`.
  private def but_char(& : -> String) : String
    loop do
      type = yield
      return type unless type == "char"
    end
  end

  # A type, made of *types*.
  private def type(types : Array(Type), depth : Int32 = 0) : String
    kind = @random.rand(depth < 3 ? 14 : 6)
    return PRIMITIVES.sample(@random) if kind < 3 || kind < 6 && types.empty?
    if kind < 6
      type = types.sample(@random)
      return type.kind.borrow? ? "borrow<#{type.name}>" : type.name
    end
    owned = owned(types)
    inner = -> { type(owned, depth + 1) }
    case kind
    when  6 then "list<#{inner.call}>"
    when  7 then "option<#{inner.call}>"
    when  8 then "tuple<#{inner.call}, #{inner.call}>"
    when  9 then "tuple<#{inner.call}>"
    when 10 then "result<#{inner.call}, #{inner.call}>"
    when 11 then "result<_, #{inner.call}>"
    when 12 then "stream<#{but_char { inner.call }}>"
    else         "future<#{inner.call}>"
    end
  end

  private def owned(types : Array(Type)) : Array(Type)
    types.reject(&.kind.borrow?)
  end

  private def parameters(names : RandomNames, types : Array(Type), most : Int32) : String
    times(0, most) { "#{names.next}: #{type(types)}" }.join(", ")
  end

  # What comes after the name of a function. No parameter has the name *taken*.
  private def function(types : Array(Type), taken : String? = nil) : String
    names = RandomNames.new(@random)
    names.take(taken) if taken
    all = types + types.select(&.kind.resource?).map { |type| Type.new(type.name, Kind::Borrow) }
    result = chance(0.7) ? " -> #{type(types)}" : ""
    "func(#{parameters(names, all, 4)})#{result};"
  end

  private def definitions(names : RandomNames, types : Array(Type)) : Array(String)
    lines = [] of String
    times(0, 6) do
      name = names.next
      lines << documentation
      type = Type.new(name, define(name, types, lines))
      types << type
    end
    times(0, 4) { lines << documentation << "#{names.next}: #{asynchronous}#{function(types)}" }
    lines
  end

  private def asynchronous : String
    pick("", "", "async ")
  end

  # Defines a type of any kind.
  private def define(name : String, types : Array(Type), lines : Array(String)) : Kind
    inside = RandomNames.new(@random)
    case @random.rand(7)
    when 0
      lines << "record #{name} { #{members(5) { "#{inside.next}: #{type(types)}" }} }"
    when 1
      lines << "variant #{name} { #{members(5) { "#{inside.next}#{"(#{type(types)})" if chance(0.6)}" }} }"
    when 2
      lines << "enum #{name} { #{members(9) { inside.next }} }"
    when 3
      lines << "flags #{name} { #{members(32) { inside.next }} }"
    when 4
      lines << "type #{name} = #{but_char { type(types) }};"
    else
      inside.take(name)
      define_resource(name, inside, types, lines)
      return Kind::Resource
    end
    Kind::Value
  end

  private def members(most : Int32, & : -> String) : String
    times(1, most) { "#{documentation}#{yield}" }.join(", ")
  end

  private def define_resource(name : String, inside : RandomNames, types : Array(Type), lines : Array(String)) : Nil
    known = types + [Type.new(name, Kind::Resource)]
    lines << "resource #{name} {"
    lines << "constructor(#{parameters(RandomNames.new(@random), types, 3)});" if chance(0.5)
    times(0, 5) do
      lines << documentation << "#{inside.next}: #{pick("", "", "static ")}#{asynchronous}#{function(known, "self")}"
    end
    lines << "}"
  end

  private def uses(names : RandomNames, types : Array(Type)) : Array(String)
    lines = [] of String
    @interfaces.each do |interface, theirs|
      some = theirs.select { chance(0.3) }.map { |type| {type, names.next} }
      next if some.empty?
      lines << "use #{interface}.{#{some.join(", ") { |type, name| "#{type.name} as #{name}" }}};"
      some.each { |type, name| types << Type.new(name, type.kind) }
    end
    lines
  end

  private def interface(name : String) : {String, Array(Type)}
    names, types = RandomNames.new(@random), [] of Type
    lines = uses(names, types) + definitions(names, types)
    {"#{documentation}interface #{name} #{braces(lines)}\n", types}
  end

  private def braces(lines : Array(String)) : String
    "{\n#{lines.reject(&.empty?).join('\n')}\n}"
  end

  private def world(name : String) : String
    # Everything in a world shares one scope, apart from what is exported.
    names, exported, types = RandomNames.new(@random), RandomNames.new(@random), [] of Type
    lines = uses(names, types)
    @interfaces.each_key do |interface|
      {"import", "export"}.each { |word| lines << "#{word} #{interface};" if chance(0.5) }
    end
    { {"import", names}, {"export", exported} }.each do |word, scope|
      times(0, 3) do
        own = scope.next
        exported.take(own)
        names.take(own)
        if chance(0.3)
          lines << "#{word} #{own}: interface #{braces(definitions(RandomNames.new(@random), [] of Type))}"
        else
          lines << documentation << "#{word} #{own}: #{asynchronous}#{function(types)}"
        end
      end
    end
    "#{documentation}world #{name} #{braces(lines)}\n"
  end
end
