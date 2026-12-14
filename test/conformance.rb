# Portable behavioral tests. mruby runs this file through its normal assert
# harness; tools/test_cruby.rb supplies the same small assertion interface.
# Expected wire bytes are written explicitly, independently of the codecs.

module BinDataConformance
  def self.bytes(hex)
    output = ""
    index = 0
    while index < hex.length
      output << hex[index, 2].to_i(16).chr
      index += 2
    end
    output.respond_to?(:b) ? output.b : output
  end

  def self.number(type, endian = nil)
    klass = Class.new(BinData::Record)
    klass.endian(endian) if endian
    klass.send(type, :number)
    klass
  end

  class Point < BinData::Record
    endian :little
    int32 :x
    int32 :y
  end

  class Positioned < BinData::Record
    endian :little
    uint8 :tag
    record :position, type: Point
  end

  class Nested < BinData::Record
    record :child, type: Positioned
  end

  class Packet < BinData::Record
    endian :little
    uint16 :data_len, value: -> { data.bytesize }
    string :data, read_length: :data_len
  end

  class Counted < BinData::Record
    endian :little
    uint8 :count
    array :items, type: :uint16, initial_length: :count
  end

  class PointList < BinData::Record
    endian :little
    uint8 :count
    array :points, type: Point, initial_length: :count
  end

  class ArchiveEntry < BinData::Record
    endian :little
    uint16 :version
    uint32 :entry_id
    uint16 :category
    uint32 :timestamp
    uint16 :label_len, value: -> { label.bytesize }
    string :label, read_length: :label_len
  end

  class Parent < BinData::Record
    endian :big
    uint8 :a
  end

  class Child < Parent
    uint16 :b
  end

  class Sibling < Parent
    uint32 :c
  end

  class ChunkReader
    attr_reader :position

    def initialize(data, chunk_size = 1)
      @data = data
      @chunk_size = chunk_size
      @position = 0
    end

    def read(count)
      return "" if count == 0
      return nil if @position >= @data.bytesize
      count = @chunk_size if count > @chunk_size
      remaining = @data.bytesize - @position
      count = remaining if count > remaining
      part = @data.byteslice(@position, count)
      @position += part.bytesize
      part
    end
  end

  class ChunkWriter
    attr_reader :data

    def initialize(chunk_size = 1)
      @data = ""
      @chunk_size = chunk_size
    end

    def write(data)
      count = data.bytesize
      count = @chunk_size if count > @chunk_size
      @data << data.byteslice(0, count)
      count
    end
  end
end

assert("little endian integer bytes match independent vectors") do
  [
    [:uint8, 0xab, "ab"],
    [:uint16, 0x1234, "3412"],
    [:uint32, 0x89abcdef, "efcdab89"],
    [:uint64, 0x0123456789abcdef, "efcdab8967452301"]
  ].each do |type, value, hex|
    klass = BinDataConformance.number(type, :little)
    bytes = BinDataConformance.bytes(hex)
    assert_equal bytes, klass.new(number: value).to_binary_s
    assert_equal value, klass.read(bytes).number
  end
end

assert("big endian integer bytes match independent vectors") do
  [
    [:uint16, 0x1234, "1234"],
    [:uint32, 0x89abcdef, "89abcdef"],
    [:uint64, 0x0123456789abcdef, "0123456789abcdef"]
  ].each do |type, value, hex|
    klass = BinDataConformance.number(type, :big)
    bytes = BinDataConformance.bytes(hex)
    assert_equal bytes, klass.new(number: value).to_binary_s
    assert_equal value, klass.read(bytes).number
  end
end

assert("explicit endian field names override the record endian") do
  klass = Class.new(BinData::Record) do
    endian :little
    uint16be :a
    int32be :b
    uint16le :c
  end
  bytes = BinDataConformance.bytes("1234fffffffe7856")
  obj = klass.new(a: 0x1234, b: -2, c: 0x5678)
  assert_equal bytes, obj.to_binary_s
  assert_equal({ a: 0x1234, b: -2, c: 0x5678 }, klass.read(bytes).snapshot)
end

assert("explicit endian types work without a record default") do
  klass = BinDataConformance.number(:uint32be)
  assert_equal BinDataConformance.bytes("12345678"),
               klass.new(number: 0x12345678).to_binary_s
end

assert("signed integer minima and maxima remain exact") do
  [
    [:int8, -128, "80", 127, "7f"],
    [:int16, -32768, "0080", 32767, "ff7f"],
    [:int32, -2147483648, "00000080", 2147483647, "ffffff7f"],
    [:int64, -9223372036854775808, "0000000000000080",
     9223372036854775807, "ffffffffffffff7f"]
  ].each do |type, minimum, min_hex, maximum, max_hex|
    klass = BinDataConformance.number(type, :little)
    [[minimum, min_hex], [maximum, max_hex]].each do |value, hex|
      bytes = BinDataConformance.bytes(hex)
      assert_equal bytes, klass.new(number: value).to_binary_s
      assert_equal value, klass.read(bytes).number
    end
  end
end

assert("full unsigned 64 bit range does not round through Float") do
  klass = BinDataConformance.number(:uint64, :big)
  maximum = 18446744073709551615
  bytes = BinDataConformance.bytes("ffffffffffffffff")
  assert_equal bytes, klass.new(number: maximum).to_binary_s
  assert_equal maximum, klass.read(bytes).number
  assert_true klass.read(bytes).number.is_a?(Integer)
end

assert("signed negative one has two's complement representation") do
  [:int8, :int16, :int32, :int64].each_with_index do |type, index|
    klass = BinDataConformance.number(type, :big)
    bytes = BinDataConformance.bytes("ff" * (1 << index))
    assert_equal bytes, klass.new(number: -1).to_binary_s
    assert_equal(-1, klass.read(bytes).number)
  end
end

assert("unsigned values outside their wire range are rejected") do
  [[8, 256], [16, 65536], [32, 4294967296],
   [64, 18446744073709551616]].each do |width, too_large|
    klass = BinDataConformance.number(("uint" + width.to_s).to_sym, :little)
    assert_raise(RangeError) { klass.new(number: -1).to_binary_s }
    assert_raise(RangeError) { klass.new(number: too_large).to_binary_s }
  end
end

assert("signed values outside their wire range are rejected") do
  [[8, -129, 128], [16, -32769, 32768],
   [32, -2147483649, 2147483648],
   [64, -9223372036854775809, 9223372036854775808]].each do |width, low, high|
    klass = BinDataConformance.number(("int" + width.to_s).to_sym, :big)
    assert_raise(RangeError) { klass.new(number: low).to_binary_s }
    assert_raise(RangeError) { klass.new(number: high).to_binary_s }
  end
end

assert("integer fields reject fractional numbers and numeric strings") do
  klass = BinDataConformance.number(:uint16, :little)
  assert_raise(TypeError) { klass.new(number: 1.5).to_binary_s }
  assert_raise(TypeError) { klass.new(number: "1").to_binary_s }
end

assert("getters expose Ruby values and setters update encoded fields") do
  klass = BinDataConformance.number(:uint16, :little)
  obj = klass.new(number: 7)
  assert_true obj.number.is_a?(Integer)
  obj.number = 0x1234
  assert_equal BinDataConformance.bytes("3412"), obj.to_binary_s
  obj[:number] = 9
  assert_equal 9, obj[:number]
  assert_equal({ number: 9 }, obj.snapshot)
end

assert("class and instance read return records with decoded values") do
  klass = BinDataConformance.number(:uint16, :little)
  bytes = BinDataConformance.bytes("3412")
  assert_equal 0x1234, klass.read(bytes).number
  obj = klass.new(number: 1)
  assert_true obj.equal?(obj.read(bytes))
  assert_equal 0x1234, obj.number
end

assert("read consumes one record while read_exact rejects trailing bytes") do
  klass = BinDataConformance.number(:uint16, :little)
  assert_equal 0x1234, klass.read(BinDataConformance.bytes("3412aa")).number
  assert_raise(BinData::DecodeError) do
    klass.read_exact(BinDataConformance.bytes("3412aa"))
  end
  assert_equal 0x1234, klass.read_exact(BinDataConformance.bytes("3412")).number
end

assert("failed reads leave the destination record unchanged") do
  obj = BinDataConformance::Packet.new(data: "old")
  assert_raise(BinData::TruncatedError) { obj.read("\x04\0AB") }
  assert_equal "old", obj.data
  assert_equal 3, obj.data_len
  assert_raise(BinData::DecodeError) { obj.read_exact("\x01\0Aextra") }
  assert_equal "old", obj.data
end

assert("fixed byte strings preserve embedded NUL and non-ASCII bytes") do
  klass = Class.new(BinData::Record) { string :data, length: 4 }
  bytes = BinDataConformance.bytes("410042ff")
  obj = klass.new(data: bytes)
  assert_equal bytes, obj.to_binary_s
  assert_equal bytes, klass.read(bytes).data
  assert_equal 4, obj.num_bytes
end

assert("string lengths count bytes in UTF-8 input") do
  klass = Class.new(BinData::Record) { string :text, length: 5 }
  text = "caf\u00e9"
  bytes = BinDataConformance.bytes("636166c3a9")
  assert_equal bytes, klass.new(text: text).to_binary_s
  assert_equal bytes, klass.read(bytes).text
end

assert("fixed strings reject short and long assignments without padding") do
  klass = Class.new(BinData::Record) { string :data, length: 3 }
  assert_raise(BinData::EncodeError) { klass.new(data: "ab").to_binary_s }
  assert_raise(BinData::EncodeError) { klass.new(data: "abcd").to_binary_s }
end

assert("string fields reject non-string values") do
  klass = Class.new(BinData::Record) { string :data, length: 1 }
  assert_raise(TypeError) { klass.new(data: 4).to_binary_s }
end

assert("a byte length reference reads embedded NULs and leaves trailing data") do
  bytes = BinDataConformance.bytes("0300410042")
  obj = BinDataConformance::Packet.read(bytes + "tail")
  assert_equal BinDataConformance.bytes("410042"), obj.data
  assert_equal 3, obj.data_len
  assert_equal bytes, obj.to_binary_s
end

assert("computed length is recalculated after changing the payload") do
  obj = BinDataConformance::Packet.new(data: "A")
  assert_equal BinDataConformance.bytes("010041"), obj.to_binary_s
  obj.data = "cafe"
  assert_equal BinDataConformance.bytes("040063616665"), obj.to_binary_s
  assert_equal 6, obj.num_bytes
end

assert("length procs run in the containing record") do
  klass = Class.new(BinData::Record) do
    uint8 :count
    string :data, read_length: -> { count }
  end
  bytes = BinDataConformance.bytes("024142")
  assert_equal bytes, klass.new(count: 2, data: "AB").to_binary_s
  assert_equal "AB", klass.read(bytes).data
end

assert("declared dynamic length must agree with bytes written") do
  klass = Class.new(BinData::Record) do
    uint8 :count
    string :data, read_length: :count
  end
  assert_raise(BinData::EncodeError) do
    klass.new(count: 2, data: "ABC").to_binary_s
  end
end

assert("zero length byte strings read and write no bytes") do
  klass = Class.new(BinData::Record) do
    string :empty, length: 0
    uint8 :tag
  end
  obj = klass.read("\x7f")
  assert_equal "", obj.empty
  assert_equal "\x7f", obj.to_binary_s
  assert_equal 1, obj.num_bytes
end

assert("stringz emits one terminator and exposes text without it") do
  klass = Class.new(BinData::Record) { stringz :text }
  assert_equal "abc\0", klass.new(text: "abc").to_binary_s
  assert_equal "abc", klass.read("abc\0tail").text
  assert_equal "\0", klass.new(text: "").to_binary_s
end

assert("stringz max_length includes the terminator") do
  klass = Class.new(BinData::Record) { stringz :text, max_length: 4 }
  assert_equal "abc\0", klass.new(text: "abc").to_binary_s
  assert_equal "abc", klass.read("abc\0").text
  assert_raise(BinData::EncodeError) { klass.new(text: "abcd").to_binary_s }
end

assert("stringz rejects embedded NUL instead of discarding data") do
  klass = Class.new(BinData::Record) { stringz :text }
  assert_raise(BinData::EncodeError) do
    klass.new(text: "a\0b").to_binary_s
  end
end

assert("stringz distinguishes end of input from a missing bounded terminator") do
  unbounded = Class.new(BinData::Record) { stringz :text }
  bounded = Class.new(BinData::Record) { stringz :text, max_length: 3 }
  assert_raise(BinData::TruncatedError) { unbounded.read("abc") }
  assert_raise(BinData::DecodeError) { bounded.read("abc\0") }
end

assert("stringz rejects read_length because it is a terminator-based type") do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { stringz :data, read_length: 3 }.new
  end
end

assert("nested records serialize field by field and expose their own getters") do
  bytes = BinDataConformance.bytes("07ffffffff02000000")
  obj = BinDataConformance::Positioned.new(tag: 7, position: { x: -1, y: 2 })
  assert_equal bytes, obj.to_binary_s
  decoded = BinDataConformance::Positioned.read(bytes)
  assert_equal(-1, decoded.position.x)
  assert_equal 2, decoded.position.y
  assert_equal({ tag: 7, position: { x: -1, y: 2 } }, decoded.snapshot)
end

assert("fixed arrays preserve order and integer endian") do
  klass = Class.new(BinData::Record) do
    endian :little
    array :items, type: :uint16, initial_length: 3
  end
  bytes = BinDataConformance.bytes("3412cdab0000")
  obj = klass.new(items: [0x1234, 0xabcd, 0])
  assert_equal bytes, obj.to_binary_s
  assert_equal [0x1234, 0xabcd, 0], klass.read(bytes).items
  assert_equal 6, obj.num_bytes
end

assert("dynamic array lengths use preceding decoded fields") do
  bytes = BinDataConformance.bytes("033412cdab0000")
  obj = BinDataConformance::Counted.read(bytes)
  assert_equal 3, obj.count
  assert_equal [0x1234, 0xabcd, 0], obj.items
  assert_equal bytes, obj.to_binary_s
end

assert("array length procs run in the containing record") do
  klass = Class.new(BinData::Record) do
    uint8 :count
    array :items, type: :uint8, initial_length: -> { count }
  end
  assert_equal [9, 8], klass.read("\x02\x09\x08").items
  assert_equal "\x02\x09\x08", klass.new(count: 2, items: [9, 8]).to_binary_s
end

assert("arrays of records decode into records and snapshot into hashes") do
  bytes = BinDataConformance.bytes("020100000002000000ffffffff03000000")
  obj = BinDataConformance::PointList.read(bytes)
  assert_equal 2, obj.points.length
  assert_equal(-1, obj.points[1].x)
  assert_equal({ count: 2, points: [{ x: 1, y: 2 }, { x: -1, y: 3 }] },
               obj.snapshot)
  assert_equal bytes, obj.to_binary_s
end

assert("array assignment must match its declared length when written") do
  assert_raise(BinData::EncodeError) do
    BinDataConformance::Counted.new(count: 2, items: [1]).to_binary_s
  end
  assert_raise(BinData::EncodeError) do
    BinDataConformance::Counted.new(count: 1, items: [1, 2]).to_binary_s
  end
end

assert("zero count arrays consume no element bytes") do
  obj = BinDataConformance::Counted.read("\0tail")
  assert_equal [], obj.items
  assert_equal "\0", obj.to_binary_s
end

assert("initial_value applies until the field is assigned or read") do
  klass = Class.new(BinData::Record) { uint8 :number, initial_value: 7 }
  obj = klass.new
  assert_equal 7, obj.number
  assert_equal "\x07", obj.to_binary_s
  obj.number = 9
  assert_equal "\x09", obj.to_binary_s
  assert_equal 3, klass.read("\x03").number
end

assert("constant field assertions validate incoming wire data") do
  klass = Class.new(BinData::Record) { uint8 :magic, assert: 0x42 }
  assert_equal 0x42, klass.read("\x42").magic
  assert_raise(BinData::DecodeError) { klass.read("\x41") }
end

assert("assertion procs receive the value and can inspect sibling fields") do
  klass = Class.new(BinData::Record) do
    uint8 :minimum
    uint8 :number, assert: ->(value) { value >= minimum }
  end
  assert_equal 5, klass.read("\x03\x05").number
  assert_raise(BinData::DecodeError) { klass.read("\x05\x03") }
end

assert("subclasses inherit fields and endian without changing sibling schemas") do
  assert_equal "\x01", BinDataConformance::Parent.new(a: 1).to_binary_s
  assert_equal BinDataConformance.bytes("011234"),
               BinDataConformance::Child.new(a: 1, b: 0x1234).to_binary_s
  assert_equal BinDataConformance.bytes("0101020304"),
               BinDataConformance::Sibling.new(a: 1, c: 0x01020304).to_binary_s
end

assert("unknown endianness is rejected") do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { endian :native }.new
  end
end

assert("duplicate field names and method collisions are rejected") do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      uint8 :a
      uint8 :a
    end.new
  end
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { uint8 :to_binary_s }.new
  end
end

assert("unknown field options are rejected instead of silently ignored") do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { uint8 :a, typo: true }.new
  end
end

assert("unknown input fields are rejected") do
  klass = BinDataConformance.number(:uint8)
  assert_raise(ArgumentError) { klass.new(nubmer: 1) }
  assert_raise(ArgumentError) { klass.new[:nubmer] = 1 }
end

assert("every truncated prefix of a length-delimited archive entry is rejected") do
  bytes = BinDataConformance.bytes("0100443322110700040302010300410042")
  index = 0
  while index < bytes.bytesize
    assert_raise(BinData::TruncatedError) do
      BinDataConformance::ArchiveEntry.read(bytes.byteslice(0, index))
    end
    index += 1
  end
  obj = BinDataConformance::ArchiveEntry.read_exact(bytes)
  assert_equal 0x11223344, obj.entry_id
  assert_equal 7, obj.category
  assert_equal BinDataConformance.bytes("410042"), obj.label
  assert_equal bytes, obj.to_binary_s
end

assert("blocking stream reads accumulate short chunks without overreading") do
  bytes = BinDataConformance.bytes("0300410042")
  stream = BinDataConformance::ChunkReader.new(bytes + "tail")
  obj = BinDataConformance::Packet.read(stream)
  assert_equal BinDataConformance.bytes("410042"), obj.data
  assert_equal bytes.bytesize, stream.position
end

assert("blocking stream EOF is a truncation error") do
  stream = BinDataConformance::ChunkReader.new("\x03\0AB")
  assert_raise(BinData::TruncatedError) { BinDataConformance::Packet.read(stream) }
end

assert("stream writes accumulate short successful writes") do
  obj = BinDataConformance::Packet.new(data: "ABC")
  stream = BinDataConformance::ChunkWriter.new(1)
  assert_true obj.equal?(obj.write(stream))
  assert_equal BinDataConformance.bytes("0300414243"), stream.data
end

assert("a zero-progress stream writer fails instead of looping") do
  obj = BinDataConformance::Packet.new(data: "A")
  stream = BinDataConformance::ChunkWriter.new(0)
  assert_raise(BinData::EncodeError) { obj.write(stream) }
end

assert("max_bytes bounds the whole decoded record") do
  bytes = BinDataConformance.bytes("0300410042")
  assert_raise(BinData::LimitError) do
    BinDataConformance::Packet.read(bytes, max_bytes: 4)
  end
  assert_equal 3, BinDataConformance::Packet.read(bytes, max_bytes: 5).data_len
end

assert("max_array_length rejects an excessive count before consuming elements") do
  stream = BinDataConformance::ChunkReader.new("\xff" + "\0" * 510)
  assert_raise(BinData::LimitError) do
    BinDataConformance::Counted.read(stream, max_array_length: 4)
  end
  assert_equal 1, stream.position
end

assert("the total element budget is shared by separate arrays") do
  klass = Class.new(BinData::Record) do
    array :first, type: :uint8, initial_length: 3
    array :second, type: :uint8, initial_length: 3
  end
  stream = BinDataConformance::ChunkReader.new("\0" * 6)
  assert_raise(BinData::LimitError) do
    klass.read(stream, max_array_length: 3, max_total_elements: 5)
  end
  assert_equal 3, stream.position
end

assert("max_depth applies across nested records") do
  bytes = BinDataConformance.bytes("070100000002000000")
  assert_raise(BinData::LimitError) do
    BinDataConformance::Nested.read(bytes, max_depth: 1)
  end
  assert_equal 1, BinDataConformance::Nested.read(bytes, max_depth: 8).child.position.x
end

assert("negative decoded lengths are rejected") do
  klass = Class.new(BinData::Record) do
    int8 :count
    string :data, read_length: :count
  end
  assert_raise(BinData::DecodeError) { klass.read("\xff") }
end

assert("static negative lengths are rejected in the schema") do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { string :data, length: -1 }.new
  end
end

assert("explicit type registration permits reusable DSL names") do
  BinData.register(:conformance_point, BinDataConformance::Point)
  klass = Class.new(BinData::Record) { conformance_point :position }
  bytes = BinDataConformance.bytes("ffffffff02000000")
  assert_equal bytes, klass.new(position: { x: -1, y: 2 }).to_binary_s
end

assert("a packet header and byte payload share a single codec") do
  klass = Class.new(BinData::Record) do
    endian :little
    uint16 :kind
    uint32 :payload_len, value: -> { payload.bytesize }
    string :payload, read_length: :payload_len
  end
  bytes = BinDataConformance.bytes("01000400000044415441")
  obj = klass.new(kind: 1, payload: "DATA")
  assert_equal bytes, obj.to_binary_s
  assert_equal 10, obj.num_bytes
  assert_equal({ kind: 1, payload_len: 4, payload: "DATA" }, klass.read_exact(bytes).snapshot)
end
