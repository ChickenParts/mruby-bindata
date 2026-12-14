# Independent public-API vectors for the descriptor/standalone integer batch.
# The bytes below are specified directly, not produced by either implementation.
module BinDataFeatureVectors
  def self.bytes(hex)
    result = "".b
    offset = 0
    while offset < hex.length
      result << hex[offset, 2].to_i(16).chr.b
      offset += 2
    end
    result
  end

  def self.record(type, order, options = {})
    klass = Class.new(BinData::Record)
    klass.endian(order)
    klass.send(type, :number, options)
    klass
  end
end

assert("wide named integer fields match independent patterns in both byte orders") do
  [
    [24, 0x123456, "123456", "563412"],
    [40, 0x0123456789, "0123456789", "8967452301"],
    [48, 0x0123456789ab, "0123456789ab", "ab8967452301"],
    [56, 0x0123456789abcd, "0123456789abcd", "cdab8967452301"],
    [128, 0x0123456789abcdeffedcba9876543210,
     "0123456789abcdeffedcba9876543210", "1032547698badcfeefcdab8967452301"]
  ].each do |bits, value, big_hex, little_hex|
    [[:big, big_hex], [:little, little_hex]].each do |order, hex|
      klass = BinDataFeatureVectors.record(("uint" + bits.to_s).to_sym, order)
      bytes = BinDataFeatureVectors.bytes(hex)
      assert_equal bytes, klass.new(number: value).to_binary_s
      assert_equal value, klass.read_exact(bytes).number
    end
  end
end

assert("wide signed extrema preserve the sign bit without Float conversion") do
  [
    [24, -8388608, 8388607, "800000", "7fffff"],
    [40, -549755813888, 549755813887, "8000000000", "7fffffffff"],
    [48, -140737488355328, 140737488355327, "800000000000", "7fffffffffff"],
    [56, -36028797018963968, 36028797018963967, "80000000000000", "7fffffffffffff"],
    [128, -170141183460469231731687303715884105728,
     170141183460469231731687303715884105727,
     "80000000000000000000000000000000", "7fffffffffffffffffffffffffffffff"]
  ].each do |bits, minimum, maximum, min_hex, max_hex|
    klass = BinDataFeatureVectors.record(("int" + bits.to_s).to_sym, :big)
    [[minimum, min_hex], [maximum, max_hex]].each do |value, hex|
      bytes = BinDataFeatureVectors.bytes(hex)
      assert_equal bytes, klass.new(number: value).to_binary_s
      assert_equal value, klass.read(bytes).number
      assert_true klass.read(bytes).number.is_a?(Integer)
    end
  end
end

assert("generic integer fields share the named codec and allow explicit signedness") do
  klass = Class.new(BinData::Record) do
    integer :a, bits: 24, signed: false, endian: :big
    integer :b, bits: 40, signed: true, endian: :little
  end
  bytes = BinDataFeatureVectors.bytes("123456feffffffff")
  obj = klass.new(a: 0x123456, b: -2)
  assert_equal bytes, obj.to_binary_s
  assert_equal({ a: 0x123456, b: -2 }, klass.read_exact(bytes).snapshot)
end

assert("standalone named integers expose assignment, value, clear and binary I/O") do
  obj = BinData::Uint24le.new(0x123456)
  assert_equal 0x123456, obj.snapshot
  assert_equal 0x123456, obj.value
  assert_equal BinDataFeatureVectors.bytes("563412"), obj.to_binary_s
  assert_equal 3, obj.num_bytes
  assert_false obj.clear?
  obj.assign(0x010203)
  assert_equal BinDataFeatureVectors.bytes("030201"), obj.to_binary_s
  obj.value = 7
  assert_equal 7, obj.snapshot
  obj.clear
  assert_true obj.clear?
  assert_equal 0, obj.value
  assert_true obj.equal?(obj.read(BinDataFeatureVectors.bytes("563412")))
  assert_equal 0x123456, obj.value
end

assert("standalone 128-bit values preserve both signed and unsigned extrema") do
  maximum = 340282366920938463463374607431768211455
  minimum = -170141183460469231731687303715884105728
  unsigned_bytes = BinDataFeatureVectors.bytes("ffffffffffffffffffffffffffffffff")
  signed_bytes = BinDataFeatureVectors.bytes("80000000000000000000000000000000")
  assert_equal unsigned_bytes, BinData::Uint128le.new(maximum).to_binary_s
  assert_equal maximum, BinData::Uint128le.read(unsigned_bytes).snapshot
  assert_equal signed_bytes, BinData::Int128be.new(minimum).to_binary_s
  assert_equal minimum, BinData::Int128be.read(signed_bytes).snapshot
end

assert("generic standalone integers receive their width and order as parameters") do
  unsigned = BinData::Uint.new(0x0102030405, bits: 40, endian: :little)
  signed = BinData::Int.new(-2, bits: 48, endian: :big)
  assert_equal BinDataFeatureVectors.bytes("0504030201"), unsigned.to_binary_s
  assert_equal BinDataFeatureVectors.bytes("fffffffffffe"), signed.to_binary_s
  unsigned.read(BinDataFeatureVectors.bytes("8967452301"))
  assert_equal 0x0123456789, unsigned.value
  assert_equal(-2, signed.value)
end

assert("standalone options-only construction retains an independent initial value") do
  obj = BinData::Uint24le.new(initial_value: 0x123456)
  assert_true obj.clear?
  assert_equal 0x123456, obj.value
  obj.assign(7)
  assert_equal 7, obj.value
  obj.clear
  assert_true obj.clear?
  assert_equal 0x123456, obj.value
end

assert("saturating record assignment matches upstream at both range boundaries") do
  unsigned = BinDataFeatureVectors.record(:uint24, :little, overflow: :saturate)
  signed = BinDataFeatureVectors.record(:int40, :big, overflow: :saturate)
  assert_equal 16777215, unsigned.new(number: 16777216).number
  assert_equal 0, unsigned.new(number: -1).number
  assert_equal BinDataFeatureVectors.bytes("ffffff"),
               unsigned.new(number: 16777216).to_binary_s
  assert_equal 549755813887, signed.new(number: 549755813888).number
  assert_equal(-549755813888, signed.new(number: -549755813889).number)
  assert_equal BinDataFeatureVectors.bytes("8000000000"),
               signed.new(number: -549755813889).to_binary_s
end

assert("standalone saturation normalizes explicit assignments immediately") do
  obj = BinData::Int24be.new(8388608, overflow: :saturate)
  assert_equal 8388607, obj.value
  obj.assign(-8388609)
  assert_equal(-8388608, obj.value)
  assert_equal BinDataFeatureVectors.bytes("800000"), obj.to_binary_s
end

assert("wrapping signed fields applies modulo width and two's-complement interpretation") do
  klass = BinDataFeatureVectors.record(:int24, :little, overflow: :wrap)
  assert_equal(-8388608, klass.new(number: 8388608).number)
  assert_equal 8388607, klass.new(number: -8388609).number
  assert_equal BinDataFeatureVectors.bytes("000080"),
               klass.new(number: 8388608).to_binary_s
  assert_equal BinDataFeatureVectors.bytes("ffff7f"),
               klass.new(number: -8388609).to_binary_s
end

assert("record overflow defaults propagate to arrays and allow a field override") do
  klass = Class.new(BinData::Record) do
    endian :little
    overflow :wrap
    uint24 :wrapped
    uint24 :saturated, overflow: :saturate
    array :items, type: :uint24, initial_length: 1
  end
  bytes = BinDataFeatureVectors.bytes("010000ffffffffffff")
  obj = klass.new(wrapped: 16777217, saturated: 16777217, items: [-1])
  assert_equal bytes, obj.to_binary_s
end

assert("wide integer overflow remains strict unless explicitly selected") do
  klass = BinDataFeatureVectors.record(:uint24, :little)
  assert_raise(RangeError) { klass.new(number: 16777216) }
  assert_raise(RangeError) { BinData::Uint128be.new(340282366920938463463374607431768211456) }
end

assert("recursive fixed arrays use the element's type parameters") do
  strings = Class.new(BinData::Record) do
    array :labels, type: [:string, { length: 2 }], initial_length: 2
  end
  numbers = Class.new(BinData::Record) do
    array :rows, type: [:array, { type: :uint8, initial_length: 3 }], initial_length: 2
  end
  assert_equal "ABCD", strings.new(labels: ["AB", "CD"]).to_binary_s
  assert_equal ["AB", "CD"], strings.read("ABCD").labels
  bytes = BinDataFeatureVectors.bytes("010203040506")
  assert_equal bytes, numbers.new(rows: [[1, 2, 3], [4, 5, 6]]).to_binary_s
  assert_equal [[1, 2, 3], [4, 5, 6]], numbers.read(bytes).rows
  assert_raise(BinData::LimitError) { numbers.read(bytes, max_total_elements: 7) }
end
