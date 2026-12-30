require "../../spec_helper"

# Bindings for the guests in `spec/guests`, which are written in Rust, and hosts
# for them. `conformance/guests_spec.cr` uses the same specs for guests that are
# written in Crystal.
bindings "spec/guests/wit", world: "caller"
bindings "spec/guests/wit", world: "implementer"

module Guests
  include Awsm

  DIRECTORY   = ENV["AWSM_GUESTS"]? || "#{__DIR__}/../../guests"
  CALLER      = Awsm::Component.load(File.read("#{DIRECTORY}/caller.wasm").to_slice)
  IMPLEMENTER = Awsm::Component.load(File.read("#{DIRECTORY}/implementer.wasm").to_slice)

  # Adds what the guests import apart from what the specs are about.
  class_property environment : Component::Linker, Component::Store -> = ->(linker : Component::Linker, store : Component::Store) { }

  # An instance of the guest that calls the host.
  def self.caller(host : Host = Host.new) : Caller::Instance
    linker = Component::Linker.new
    store = Component::Store.new
    environment.call(linker, store)
    Caller.link(linker, host)
    Caller::Clock.link(linker, host)
    Caller::Test::Kinds::Values.link(linker, host)
    Caller::Test::Kinds::Objects.link(linker, host)
    Caller::Test::Kinds::Transfers.link(linker, host)
    Caller.instantiate(store, linker, CALLER)
  end

  # An instance of the guest that implements everything itself.
  def self.implementer : Implementer::Instance
    linker = Component::Linker.new
    store = Component::Store.new
    environment.call(linker, store)
    Implementer.instantiate(store, linker, IMPLEMENTER)
  end

  # Returns what it gets, and remembers it.
  class Host
    include Awsm::Bindings
    include Caller::Host
    include Caller::Clock::Host
    include Caller::Test::Kinds::Values::Host
    include Caller::Test::Kinds::Objects::Host
    include Caller::Test::Kinds::Transfers::Host

    alias Context = Awsm::Component::Caller
    alias Values = Caller::Test::Kinds::Values
    alias Objects = Caller::Test::Kinds::Objects
    alias Shape = Values::Shape

    getter notes = [] of Caller::Note
    getter scalars : Values::Scalars?
    getter nested : Values::Nested?
    getter files = [] of File
    @level = 0_u32

    def log(caller : Context, note : Caller::Note) : Nil
      @notes << note
    end

    def now(caller : Context) : UInt64
      41_u64
    end

    def echo_scalars(caller : Context, value : Values::Scalars) : Values::Scalars
      @scalars = value
    end

    def echo_nested(caller : Context, value : Values::Nested) : Values::Nested
      @nested = value
    end

    def invert(caller : Context, value : Ok(Nil) | Err(Nil)) : Ok(Nil) | Err(Nil)
      value.is_a?(Ok) ? Err.new : Ok.new
    end

    def check(caller : Context, value : Ok(UInt32) | Err(Shape)) : Ok(Nil) | Err(Shape)
      value.is_a?(Ok) ? Ok.new : value
    end

    def describe(caller : Context, error : Awsm::Component::ErrorContext) : String
      "host: #{error.message}"
    end

    def slow(caller : Context, value : Shape, end_ : UInt32) : Shape?
      sleep 1.millisecond
      value if end_ > 0
    end

    def level(caller : Context) : UInt32
      @level
    end

    def set_level(caller : Context, value : UInt32) : Ok(Nil) | Err(String)
      return Err.new("#{value} is too high") if value > 100
      @level = value
      Ok.new
    end

    class File
      include Objects::File
      getter current_name : String
      getter current_mode = 6_u8
      getter? dropped = false

      def initialize(@current_name : String)
      end

      def name(caller : Context) : String
        @current_name
      end

      def rename(caller : Context, name : String) : Nil
        @current_name = name
      end

      def size(caller : Context) : UInt64
        sleep 1.millisecond
        @current_name.bytesize.to_u64
      end

      def mode(caller : Context) : UInt8
        @current_mode
      end

      def set_mode(caller : Context, value : UInt8) : Nil
        @current_mode = value
      end

      def drop : Nil
        @dropped = true
      end
    end

    def new_file(caller : Context, name : String) : Objects::File
      File.new(name).tap { |file| @files << file }
    end

    def file_open(caller : Context, name : String) : Ok(Objects::File) | Err(String)
      return Err.new("a file needs a name") if name.empty?
      Ok(Objects::File).new(new_file(caller, name))
    end

    def merge(caller : Context, files : Array(Objects::File), target : Objects::File) : Objects::Slot
      label = target.name(caller)
      target.rename(caller, files.join("+", &.name(caller)))
      Objects::Slot.new(label, target)
    end

    def take(caller : Context, slot : Objects::Slot) : Objects::Document?
      slot.file unless slot.label == "nothing"
    end

    def bytes(caller : Context, data : Stream(UInt8)) : Stream(UInt8)
      Stream(UInt8).new do |writer|
        while chunk = data.read_bytes
          break unless writer.write(chunk.map { |byte| byte &+ 1 })
        end
      end
    end

    def shapes(caller : Context, items : Stream(Shape)) : Stream(Shape)
      items
    end

    def files(caller : Context, items : Stream(Objects::File)) : Stream(Objects::File)
      Stream(Objects::File).new do |writer|
        items.each do |file|
          file.rename(caller, "#{file.name(caller)}!")
          writer.send(file)
        end
      end
    end

    def count(caller : Context, ticks : Stream(Nil)) : UInt32
      count = 0_u32
      ticks.each { count += 1 }
      count
    end

    def later(caller : Context, value : Future(Shape)) : Future(Ok(Shape) | Err(String))
      Future(Ok(Shape) | Err(String)).new { Ok.new(value.read).as(Ok(Shape) | Err(String)) }
    end

    def signal(caller : Context, before : Future(Nil)) : Future(Nil)
      Future(Nil).new { before.read }
    end
  end

  # Returns something else than it gets.
  class ForgingHost < Host
    property shape = Shape.none
    property corners = [] of Int16

    def check(caller : Context, value : Ok(UInt32) | Err(Shape)) : Ok(Nil) | Err(Shape)
      Err.new(@shape)
    end

    def echo_nested(caller : Context, value : Values::Nested) : Values::Nested
      Values::Nested.new(value.shapes, value.maybe, value.missing, value.outcomes, value.grid, value.bytes, value.index, @corners, value.digest, value.hash_, value.class_)
    end
  end
end
