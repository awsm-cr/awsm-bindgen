# Checks that garbage does not stay because something looks like a reference to it.
# `guests.py` runs this. Each check does the same again and again, and says how much
# memory is still in use after a collection, or was needed at all, in KB.
require "awsm-bindgen/runtime"
require "json"

class Node
  getter value : Int32
  getter following : Node?

  def initialize(@value, @following)
  end
end

module Checks
  class_property failures = 0

  # What is in use now.
  def self.used : UInt64
    GC.collect
    stats = GC.stats
    (stats.heap_size - stats.free_bytes) // 1024
  end

  def self.heap : UInt64
    GC.stats.heap_size // 1024
  end

  # Calls the block many times. There may be `left` KB more in use after some of these,
  # and memory may grow by `growth` KB.
  def self.check(name : String, count : Int32, left : Int32, growth : Int32, & : Int32 ->) : Nil
    used, heap = self.used, self.heap
    most = 0_i64
    count.times do |i|
      yield i
      most = Math.max(most, self.used.to_i64 - used) if i % (count // 5) == 0
    end
    grown = self.heap - heap
    return if most <= left && grown <= growth
    puts "#{name}: #{most} KB left, limit #{left}; #{grown} KB more memory, limit #{growth}"
    @@failures += 1
  end
end

@[NoInline]
def buffers(size : Int32) : Int32
  buffer = Bytes.new(size, 1)
  other = Slice(Pointer(Void)).new(size // 4, Pointer(Void).null)
  buffer[size // 2].to_i + other.size
end

@[NoInline]
def list(size : Int32) : Int32
  head = nil
  size.times { |i| head = Node.new(i, head) }
  sum = 0
  while head
    sum &+= head.value
    head = head.following
  end
  sum
end

@[NoInline]
def collections(size : Int32) : Int32
  nodes = Array.new(size) { |i| Node.new(i, nil) }
  groups = nodes.map { |node| Node.new(node.value * 2, node) }.select { |node| node.value % 3 == 0 }.group_by(&.value.% 100)
  groups.sum { |key, value| value.size + key }
end

@[NoInline]
def document(size : Int32) : Int32
  text = JSON.build { |json| json.array { size.times { |i| json.object { json.field "number #{i}", i * 0.7 } } } }
  JSON.parse(text).as_a.size
end

@[NoInline]
def fibers(size : Int32) : Int32
  channel = Channel(Int32).new
  4.times do |i|
    spawn do
      buffer = Array.new(size) { |k| Node.new(i + k, nil) }
      Fiber.yield
      channel.send(buffer.sum(&.value) & 1)
    end
  end
  4.times.sum { channel.receive }
end

@[NoInline]
def failures(size : Int32) : Int32
  Hash(String, Bytes).new.fetch("x" * size) { |key| raise KeyError.new(key) }.size
rescue error : KeyError
  error.message.try(&.size) || 0
end

# The first time, tables are filled, and stacks are allocated.
document(100)
fibers(10)
Checks.check("large buffers", 500, left: 64, growth: 16_384) { buffers(1_000_000) }
Checks.check("buffers of many sizes", 2000, left: 64, growth: 16_384) { |i| buffers(1000 + i * 700) }
Checks.check("lists", 40, left: 64, growth: 16_384) { list(100_000) }
Checks.check("collections", 60, left: 64, growth: 16_384) { collections(30_000) }
Checks.check("documents", 40, left: 128, growth: 16_384) { document(3000) }
Checks.check("fibers", 60, left: 1024, growth: 16_384) { fibers(10_000) }
Checks.check("exceptions", 200, left: 64, growth: 16_384) { failures(100_000) }
puts "failures: #{Checks.failures}"
