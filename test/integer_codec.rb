# These fixed byte strings are independent wire examples, shared by CRuby and
# mruby (including MRB_INT32). No pack/unpack or host-width arithmetic is used.
assert('arbitrary-width codecs match independent signed and unsigned vectors') do
  vectors = [
    [24, false, 0xabcdef, "\xab\xcd\xef".b],
    [24, true, -0x123456, "\xed\xcb\xaa".b],
    [40, false, 0x6789abcdef, "\x67\x89\xab\xcd\xef".b],
    [48, false, 0x456789abcdef, "\x45\x67\x89\xab\xcd\xef".b],
    [48, true, -0x123456789abc, "\xed\xcb\xa9\x87\x65\x44".b],
    [56, false, 0x23456789abcdef, "\x23\x45\x67\x89\xab\xcd\xef".b],
    [128, false, 0x0123456789abcdef0123456789abcdef,
     "\x01\x23\x45\x67\x89\xab\xcd\xef\x01\x23\x45\x67\x89\xab\xcd\xef".b],
    [128, true, -0x0123456789abcdef0123456789abcdef,
     "\xfe\xdc\xba\x98\x76\x54\x32\x10\xfe\xdc\xba\x98\x76\x54\x32\x11".b]
  ]
  vectors.each do |bits, signed, value, big|
    [:little, :big].each do |endian|
      expected = endian == :little ? big.reverse : big
      assert_equal expected, BinData::Codec.encode_integer(value, bits, signed, endian)
      assert_equal value, BinData::Codec.decode_integer(expected, bits, signed, endian)
    end
  end
end

assert('integer codecs handle signed boundaries and unsigned maximum at each width') do
  [8, 16, 24, 32, 40, 48, 56, 64, 72, 128, 256, 1024].each do |bits|
    width = bits / 8
    unsigned_max = (1 << bits) - 1
    signed_min = -(1 << (bits - 1))
    signed_max = (1 << (bits - 1)) - 1
    vectors = [
      [false, 0, "\x00".b * width],
      [false, unsigned_max, "\xff".b * width],
      [true, -1, "\xff".b * width],
      [true, signed_min, "\x80".b + "\x00".b * (width - 1)],
      [true, signed_max, "\x7f".b + "\xff".b * (width - 1)]
    ]
    vectors.each do |signed, value, big|
      [:little, :big].each do |endian|
        expected = endian == :little ? big.reverse : big
        assert_equal expected, BinData::Codec.encode_integer(value, bits, signed, endian)
        assert_equal value, BinData::Codec.decode_integer(expected, bits, signed, endian)
      end
    end
    assert_raise(RangeError) { BinData::Codec.encode_integer(unsigned_max + 1, bits, false, :little) }
    assert_raise(RangeError) { BinData::Codec.encode_integer(-1, bits, false, :little) }
    assert_raise(RangeError) { BinData::Codec.encode_integer(signed_min - 1, bits, true, :big) }
    assert_raise(RangeError) { BinData::Codec.encode_integer(signed_max + 1, bits, true, :big) }
  end
end

assert('overflow normalization is strict unless an explicit policy is requested') do
  [8, 24, 32, 48, 64, 128, 256].each do |bits|
    unsigned_max = (1 << bits) - 1
    signed_min = -(1 << (bits - 1))
    signed_max = (1 << (bits - 1)) - 1
    [0, 1, unsigned_max].each do |value|
      [:raise, :wrap, :saturate].each do |overflow|
        assert_equal value, BinData::Codec.normalize_integer(value, bits, false, overflow)
      end
    end
    [signed_min, -1, 0, 1, signed_max].each do |value|
      [:raise, :wrap, :saturate].each do |overflow|
        assert_equal value, BinData::Codec.normalize_integer(value, bits, true, overflow)
      end
    end
    [[false, -1], [false, unsigned_max + 1],
     [true, signed_min - 1], [true, signed_max + 1]].each do |signed, value|
      assert_raise(RangeError) { BinData::Codec.normalize_integer(value, bits, signed) }
      assert_raise(RangeError) { BinData::Codec.check_integer(value, bits, signed) }
    end
  end
end

assert('wrapping reduces modulo field width with signed two\'s-complement interpretation') do
  [8, 24, 32, 48, 64, 128, 256].each do |bits|
    unsigned_max = (1 << bits) - 1
    signed_min = -(1 << (bits - 1))
    signed_max = (1 << (bits - 1)) - 1
    multiple = 1 << (bits + 256)
    assert_equal 0, BinData::Codec.normalize_integer(unsigned_max + 1, bits, false, :wrap)
    assert_equal unsigned_max, BinData::Codec.normalize_integer(-1, bits, false, :wrap)
    assert_equal signed_min, BinData::Codec.normalize_integer(signed_max + 1, bits, true, :wrap)
    assert_equal signed_max, BinData::Codec.normalize_integer(signed_min - 1, bits, true, :wrap)
    assert_equal 0, BinData::Codec.normalize_integer(multiple, bits, false, :wrap)
    assert_equal 0, BinData::Codec.normalize_integer(-multiple, bits, true, :wrap)
    assert_equal 37, BinData::Codec.normalize_integer(multiple + 37, bits, false, :wrap)
    assert_equal 37, BinData::Codec.normalize_integer(multiple + 37, bits, true, :wrap)
    assert_equal unsigned_max - 36, BinData::Codec.normalize_integer(-multiple - 37, bits, false, :wrap)
    assert_equal(-37, BinData::Codec.normalize_integer(-multiple - 37, bits, true, :wrap))
  end
end

assert('saturation clamps at the signed or unsigned boundary without Float conversion') do
  [8, 24, 32, 48, 64, 128, 256].each do |bits|
    unsigned_max = (1 << bits) - 1
    signed_min = -(1 << (bits - 1))
    signed_max = (1 << (bits - 1)) - 1
    huge = 1 << (bits + 256)
    [unsigned_max + 1, huge].each do |value|
      assert_equal unsigned_max, BinData::Codec.normalize_integer(value, bits, false, :saturate)
    end
    [-1, -huge].each do |value|
      assert_equal 0, BinData::Codec.normalize_integer(value, bits, false, :saturate)
    end
    [signed_max + 1, huge].each do |value|
      assert_equal signed_max, BinData::Codec.normalize_integer(value, bits, true, :saturate)
    end
    [signed_min - 1, -huge].each do |value|
      assert_equal signed_min, BinData::Codec.normalize_integer(value, bits, true, :saturate)
    end
  end
end

assert('overflow checks cannot mistake high bigint limbs for zero') do
  # mruby 3.4 native/bigint equality may discard high limbs. Decimal strings,
  # sign comparisons and wire bytes make these expectations independent of
  # that comparison path; a numeric assert_equal alone can hide this failure.
  [128, 256, 512].each do |shift|
    huge = (1 << shift) + 7
    [false, true].each do |signed|
      [huge, -huge].each do |value|
        assert_raise(RangeError) { BinData::Codec.normalize_integer(value, 24, signed, :raise) }
        assert_raise(RangeError) { BinData::Codec.encode_integer(value, 24, signed, :little) }
      end
      wrapped = BinData::Codec.normalize_integer(huge, 24, signed, :wrap)
      assert_equal '7', wrapped.to_s
      assert_false wrapped > 0xffffff
      assert_equal "\x07\x00\x00".b, BinData::Codec.encode_integer(wrapped, 24, signed, :little)
    end
    negative_unsigned = BinData::Codec.normalize_integer(-huge, 24, false, :wrap)
    negative_signed = BinData::Codec.normalize_integer(-huge, 24, true, :wrap)
    assert_equal '16777209', negative_unsigned.to_s
    assert_equal '-7', negative_signed.to_s
    assert_equal "\xff\xff\xf9".b, BinData::Codec.encode_integer(negative_unsigned, 24, false, :big)
    assert_equal "\xff\xff\xf9".b, BinData::Codec.encode_integer(negative_signed, 24, true, :big)
    clamped = [
      [false, huge, '16777215', "\xff\xff\xff".b],
      [false, -huge, '0', "\x00\x00\x00".b],
      [true, huge, '8388607', "\x7f\xff\xff".b],
      [true, -huge, '-8388608', "\x80\x00\x00".b]
    ]
    clamped.each do |signed, value, decimal, wire|
      normalized = BinData::Codec.normalize_integer(value, 24, signed, :saturate)
      assert_equal decimal, normalized.to_s
      assert_equal wire, BinData::Codec.encode_integer(normalized, 24, signed, :big)
    end
  end
end

assert('integer value comparisons preserve high limbs in either operand order') do
  huge = 1 << 128
  [[huge, 0], [huge + 7, 7], [-huge, 0], [-huge - 7, -7]].each do |left, right|
    assert_false BinData::Codec.values_equal?(left, right)
    assert_false BinData::Codec.values_equal?(right, left)
  end
  assert_true BinData::Codec.values_equal?(huge, 1 << 128)
  assert_true BinData::Codec.values_equal?(-huge, -(1 << 128))
  assert_true BinData::Codec.values_equal?(7, 7)
  assert_false BinData::Codec.values_equal?(7, -7)
  assert_true BinData::Codec.values_equal?('same', 'same')
  assert_false BinData::Codec.values_equal?('7', 7)
end

assert('wide fields handle small bigint magnitudes without oversized right shifts') do
  [[32, -2147483648], [64, -9223372036854775808]].each do |bits, minimum|
    wire = "\x80".b + "\x00".b * (bits / 8 - 1)
    decoded = BinData::Codec.decode_integer(wire, bits, true, :big)
    # These direct comparisons deliberately exercise native Integer equality,
    # rather than hiding representation problems behind decimal comparison.
    assert_true minimum == decoded
    assert_true decoded == minimum
    assert_true minimum == BinData::Codec.normalize_integer(-(1 << (bits - 1)), bits, true)
    assert_true minimum == BinData::Codec.normalize_integer(1 << (bits - 1), bits, true, :wrap)
    assert_true minimum == BinData::Codec.normalize_integer(-(1 << bits), bits, true, :saturate)
  end
  [128, 256].each do |bits|
    width = bits / 8
    [[32, '4294967296'], [64, '18446744073709551616']].each do |shift, decimal|
      number = 1 << shift
      positive = "\x00".b * (width - shift / 8 - 1) + "\x01".b + "\x00".b * (shift / 8)
      negative = "\xff".b * (width - shift / 8) + "\x00".b * (shift / 8)
      [:little, :big].each do |endian|
        expected = endian == :little ? positive.reverse : positive
        [false, true].each do |signed|
          assert_equal decimal, BinData::Codec.normalize_integer(number, bits, signed).to_s
          assert_equal expected, BinData::Codec.encode_integer(number, bits, signed, endian)
          assert_equal decimal, BinData::Codec.decode_integer(expected, bits, signed, endian).to_s
        end
        expected_negative = endian == :little ? negative.reverse : negative
        assert_equal '-' + decimal, BinData::Codec.normalize_integer(-number, bits, true).to_s
        assert_equal expected_negative, BinData::Codec.encode_integer(-number, bits, true, endian)
        assert_equal '-' + decimal, BinData::Codec.decode_integer(expected_negative, bits, true, endian).to_s
      end
      multiple = 1 << (bits + 256)
      [multiple + number, -multiple + number].each do |value|
        [false, true].each do |signed|
          wrapped = BinData::Codec.normalize_integer(value, bits, signed, :wrap)
          assert_equal decimal, wrapped.to_s
          assert_equal positive, BinData::Codec.encode_integer(wrapped, bits, signed, :big)
        end
      end
      scalar = BinData::Uint.new(number, :bits => bits, :endian => :big)
      assert_equal decimal, scalar.snapshot.to_s
      assert_equal positive, scalar.to_binary_s
    end
    multiple = 1 << (bits + 256)
    [multiple + 7, -multiple + 7].each do |value|
      assert_equal '7', BinData::Codec.normalize_integer(value, bits, true, :wrap).to_s
    end
  end
end

assert('literal and computed integer validations reject differing high wire limbs') do
  wire = "\x00".b * 7 + "\x01".b + "\x00".b * 8
  assert_raise(BinData::DecodeError) { BinData::Uint128be.read_exact(wire, :assert => 0) }
  assert_raise(BinData::DecodeError) { BinData::Uint128be.read_exact(wire, :value => 0) }
  assert_raise(BinData::EncodeError) { BinData::Uint128be.new(1 << 64, :assert => 0).to_binary_s }
  checked = Class.new(BinData::Record) { uint128be :number, :assert => 0 }
  computed = Class.new(BinData::Record) { uint128be :number, :value => 0 }
  assert_raise(BinData::DecodeError) { checked.read_exact(wire) }
  assert_raise(BinData::DecodeError) { computed.read_exact(wire) }
end

assert('standalone equality and snapshots cannot hide unnormalized high integer limbs') do
  huge = (1 << 256) + 7
  assert_false BinData::Uint128be.new(1 << 64) == 0
  assert_false BinData::Uint128be.new(1 << 64) == BinData::Uint128be.new(0)
  wrapped = BinData::Uint24le.new(huge, :overflow => :wrap)
  assert_equal '7', wrapped.snapshot.to_s
  assert_equal "\x07\x00\x00".b, wrapped.to_binary_s
  record = Class.new(BinData::Record) do
    array :items, :type => [:int24be, {:overflow => :wrap}], :initial_length => 1
  end
  object = record.new(:items => [0])
  object.items[0] = -huge
  assert_equal '-7', object.snapshot[:items][0].to_s
  assert_equal "\xff\xff\xf9".b, object.to_binary_s
end

assert('compound assertions compare full integer values within a separate bounded budget') do
  huge = 1 << 64
  assert_false BinData::Codec.values_equal?([0], [huge])
  assert_false BinData::Codec.values_equal?({:items => [0]}, {:items => [huge]})
  assert_true BinData::Codec.values_equal?({:a => [1], :b => huge}, {:b => huge, :a => [1]})
  assert_false BinData::Codec.values_equal?({huge => 'value'}, {0 => 'value'})
  assert_raise(BinData::LimitError) do
    BinData::Codec.values_equal?([[0]], [[0]], BinData::Context.new(:max_depth => 1))
  end
  assert_raise(BinData::LimitError) do
    BinData::Codec.values_equal?([0, 1], [0, 1], BinData::Context.new(:max_total_elements => 1))
  end
  assert_true BinData::Codec.values_equal?([0], [0], BinData::Context.new(:max_bytes => 0))
  checked = Class.new(BinData::Record) do
    array :items, :type => :uint128be, :initial_length => 1, :assert => [0]
  end
  wire = "\x00".b * 7 + "\x01".b + "\x00".b * 8
  assert_raise(BinData::DecodeError) { checked.read_exact(wire) }
end

assert('integer width limits are checked before shifts or buffer allocation') do
  limit = BinData::Codec::MAX_INTEGER_BITS
  assert_equal 65_536, limit
  assert_equal limit, BinData::Codec.validate_integer_width(limit)
  assert_equal 0, BinData::Codec.check_integer(0, limit, false)
  assert_equal "\x00".b * (limit / 8), BinData::Codec.encode_integer(0, limit, false, :big)
  assert_equal 0, BinData::Codec.decode_integer("\x00".b * (limit / 8), limit, false, :big)
  [-8, 0, 1, 7, 9, 63, limit + 8, 1 << 256].each do |bits|
    assert_raise(ArgumentError) { BinData::Codec.validate_integer_width(bits) }
    assert_raise(ArgumentError) { BinData::Codec.normalize_integer(0, bits, false, :wrap) }
    assert_raise(ArgumentError) { BinData::Codec.encode_integer(0, bits, false, :little) }
    assert_raise(ArgumentError) { BinData::Codec.decode_integer(''.b, bits, false, :little) }
  end
  [nil, false, '8', :eight].each do |bits|
    assert_raise(TypeError) { BinData::Codec.validate_integer_width(bits) }
  end
end

assert('shared integer codecs reject malformed arguments in both backends') do
  [nil, false, '1', :one].each do |value|
    assert_raise(TypeError) { BinData::Codec.normalize_integer(value, 8, false, :wrap) }
  end
  [nil, false, 'wrap', :truncate].each do |overflow|
    assert_raise(ArgumentError) { BinData::Codec.normalize_integer(0, 8, false, overflow) }
  end
  [nil, 0, :signed].each do |signed|
    assert_raise(TypeError) { BinData::Codec.encode_integer(0, 8, signed, :little) }
    assert_raise(TypeError) { BinData::Codec.decode_integer("\x00".b, 8, signed, :little) }
  end
  [nil, 'little', 1].each do |endian|
    assert_raise(TypeError) { BinData::Codec.encode_integer(0, 8, false, endian) }
    assert_raise(TypeError) { BinData::Codec.decode_integer("\x00".b, 8, false, endian) }
  end
  [:native, :network].each do |endian|
    assert_raise(ArgumentError) { BinData::Codec.encode_integer(0, 8, false, endian) }
    assert_raise(ArgumentError) { BinData::Codec.decode_integer("\x00".b, 8, false, endian) }
  end
  [nil, false, [], 0].each do |bytes|
    assert_raise(TypeError) { BinData::Codec.decode_integer(bytes, 8, false, :big) }
  end
  [24, 48, 128].each do |bits|
    width = bits / 8
    [0, width - 1, width + 1].each do |length|
      assert_raise(ArgumentError) { BinData::Codec.decode_integer("\x00".b * length, bits, false, :big) }
    end
  end
  if Object.const_defined?(:Float)
    assert_raise(TypeError) { BinData::Codec.check_integer(1.0, 8, false) }
    assert_raise(TypeError) { BinData::Codec.validate_integer_width(8.0) }
  end
end
