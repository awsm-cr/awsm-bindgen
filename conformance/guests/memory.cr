# Checks that memory stays as long as it is used, and not much longer. `guests.py` runs
# this with little memory.
require "awsm-bindgen/runtime"

# The functions below have the only address of what they read, and the optimizer
# replaces it by another one, which is not in the object.
SIZES = {4, 8, 16, 64, 256}

class Counter
  class_property wrong = 0

  # Keeps the compiler from knowing better.
  @[NoInline]
  def self.same(number : Int32) : Int32
    @@seen &+= 1
    number
  end

  class_property seen = 0
  class_property last : Pointer(Int32) = Pointer(Int32).null
end

@[NoInline]
def numbers(size : Int32) : Int32*
  Pointer(Int32).malloc(size) { |i| i }
end

# Collects garbage, and uses its memory again.
@[NoInline]
def collect(size : Int32) : Nil
  GC.collect
  8.times { Counter.last = Pointer(Int32).malloc(size, -1) }
end

# Starts right after the object.
@[NoInline]
def backwards(start : Int32*, size : Int32) : Nil
  current = start + size
  number = size
  while current != start
    collect(size)
    current -= 1
    number -= 1
    Counter.wrong += 1 unless current.value == number
  end
end

# Needs the address before the object, or that of the object itself.
@[NoInline]
def with_previous(start : Int32*, size : Int32) : Nil
  i = 0
  while i < size
    collect(size)
    index = Counter.same(i + 97)
    if index >= 97
      collect(size)
      sum = start[index - 97] + (index > 97 ? start[index - 98] : 0)
      Counter.wrong += 1 unless sum == (i > 0 ? 2 * i - 1 : 0)
    end
    i += 1
  end
end

SIZES.each do |size|
  backwards(numbers(size), size)
  with_previous(numbers(size), size)
end
puts "wrong: #{Counter.wrong}"

# About 45 MB that are in use, so that it is not worth it to collect garbage before there
# is as much of that. But there is less memory.
kept = Array.new(400_000) { |i| "number #{i}, which is a bit longer than others so that it needs more memory" }
sum = 0
1_000_000.times { |i| sum += "#{i} and more text that nobody will need any longer, really".size & 1 }
puts "kept: #{kept.sum(&.size)}, #{sum}"
