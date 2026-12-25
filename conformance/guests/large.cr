# Checks that large objects can be allocated although numbers in global variables look like
# addresses in all of the memory. `guests.cr` runs this with little memory.
require "awsm-bindgen/runtime"

class Numbers
  class_property all : StaticArray(UInt32, 100) = StaticArray(UInt32, 100).new { |i| (i * 1_000_000).to_u32 }
end

before = Numbers.all.sum(0_u64)
kept = Array.new(10) { |i| Bytes.new(4_000_000, i.to_u8) }
puts "kept: #{kept.sum { |bytes| bytes[0].to_i + bytes[-1] }}, #{Numbers.all.sum(0_u64) == before}"
