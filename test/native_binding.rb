# The reference CRuby backend has no Native module. These assertions also run
# inside mrbtest, including the MRB_INT32 and MRB_UTF8_STRING configurations.
if BinData.const_defined?(:Native)
  assert('native integer parts preserve all 64 bits in both byte orders') do
    parts = [0xcdef, 0x89ab, 0x4567, 0x0123]
    little = "\xef\xcd\xab\x89\x67\x45\x23\x01".b
    big = "\x01\x23\x45\x67\x89\xab\xcd\xef".b
    assert_equal little, BinData::Native.encode_integer_parts(parts, 8, :little)
    assert_equal big, BinData::Native.encode_integer_parts(parts, 8, :big)
    assert_equal parts, BinData::Native.decode_integer_parts(little, 8, :little)
    assert_equal parts, BinData::Native.decode_integer_parts(big, 8, :big)
    assert_equal "\xff".b * 8, BinData::Native.encode_integer_parts([65535, 65535, 65535, 65535], 8, :little)
    assert_equal [65535, 65535, 65535, 65535], BinData::Native.decode_integer_parts("\xff".b * 8, 8, :big)
  end

  assert('native integer parts support every width without native integer overflow') do
    vectors = [
      [1, [255, 0, 0, 0], "\xff".b],
      [2, [65535, 0, 0, 0], "\xff\xff".b],
      [3, [65535, 255, 0, 0], "\xff".b * 3],
      [4, [65535, 65535, 0, 0], "\xff\xff\xff\xff".b],
      [5, [65535, 65535, 255, 0], "\xff".b * 5],
      [6, [65535, 65535, 65535, 0], "\xff".b * 6],
      [7, [65535, 65535, 65535, 255], "\xff".b * 7],
      [8, [65535, 65535, 65535, 65535], "\xff".b * 8]
    ]
    vectors.each do |width, parts, bytes|
      [:little, :big].each do |order|
        assert_equal bytes, BinData::Native.encode_integer_parts(parts, width, order)
        assert_equal parts, BinData::Native.decode_integer_parts(bytes, width, order)
        assert_equal "\x00".b * width, BinData::Native.encode_integer_parts([0, 0, 0, 0], width, order)
        assert_equal [0, 0, 0, 0], BinData::Native.decode_integer_parts("\x00".b * width, width, order)
      end
    end
  end

  assert('native integer parts preserve odd-width high bytes in both orders') do
    vectors = [
      [3, [0xcdef, 0xab, 0, 0], "\xab\xcd\xef".b],
      [5, [0xcdef, 0x89ab, 0x67, 0], "\x67\x89\xab\xcd\xef".b],
      [6, [0xcdef, 0x89ab, 0x4567, 0], "\x45\x67\x89\xab\xcd\xef".b],
      [7, [0xcdef, 0x89ab, 0x4567, 0x23], "\x23\x45\x67\x89\xab\xcd\xef".b]
    ]
    vectors.each do |width, parts, big|
      [:little, :big].each do |order|
        bytes = order == :little ? big.reverse : big
        assert_equal bytes, BinData::Native.encode_integer_parts(parts, width, order)
        assert_equal parts, BinData::Native.decode_integer_parts(bytes, width, order)
      end
    end
  end

  assert('native decoder accepts byte slices at every alignment') do
    parts = [0x4144, 0x4154, 0, 0]
    8.times do |offset|
      buffer = ("x" * offset + "DATA" + "tail").b
      assert_equal parts, BinData::Native.decode_integer_parts(buffer.byteslice(offset, 4), 4, :little)
    end
  end

  assert('native output is binary even when its bytes are valid multibyte UTF-8') do
    bytes = BinData::Native.encode_integer_parts([0xa9c3, 0, 0, 0], 2, :little)
    assert_equal [0xc3, 0xa9], bytes.bytes
    assert_equal 2, bytes.bytesize
    assert_equal 2, bytes.length
  end

  assert('native codecs do not mutate inputs') do
    parts = [0x4144, 0x4154, 0, 0].freeze
    bytes = "DATA".b.freeze
    assert_equal bytes, BinData::Native.encode_integer_parts(parts, 4, :little)
    assert_equal parts, BinData::Native.decode_integer_parts(bytes, 4, :little)
    assert_equal [0x4144, 0x4154, 0, 0], parts
    assert_equal "DATA".b, bytes
  end

  assert('native integer encoding rejects bad limb counts and types') do
    [[], [0], [0, 0, 0], [0, 0, 0, 0, 0]].each do |parts|
      assert_raise(ArgumentError) { BinData::Native.encode_integer_parts(parts, 8, :little) }
    end
    [nil, false, "0", {}].each do |parts|
      assert_raise(TypeError) { BinData::Native.encode_integer_parts(parts, 8, :little) }
    end
    [nil, false, "1", :one].each do |limb|
      assert_raise(TypeError) { BinData::Native.encode_integer_parts([limb, 0, 0, 0], 8, :little) }
    end
    if Object.const_defined?(:Float)
      assert_raise(TypeError) { BinData::Native.encode_integer_parts([1.0, 0, 0, 0], 8, :little) }
    end
  end

  assert('native integer encoding rejects every out-of-range limb') do
    4.times do |index|
      [-1, 65536].each do |limb|
        parts = [0, 0, 0, 0]
        parts[index] = limb
        assert_raise(RangeError) { BinData::Native.encode_integer_parts(parts, 8, :big) }
      end
    end
  end

  assert('native integer encoding refuses to truncate values to the chosen width') do
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([256, 0, 0, 0], 1, :little) }
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([0, 1, 0, 0], 2, :little) }
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([0, 256, 0, 0], 3, :big) }
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([0, 0, 1, 0], 4, :big) }
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([0, 0, 256, 0], 5, :little) }
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([0, 0, 0, 1], 6, :big) }
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([0, 0, 0, 256], 7, :little) }
    assert_raise(RangeError) { BinData::Native.encode_integer_parts([0, 0, 0, 1], 1, :big) }
  end

  assert('native codecs reject unsupported widths and coercible width values') do
    [-1, 0, 9, 1 << 30].each do |width|
      assert_raise(ArgumentError) { BinData::Native.encode_integer_parts([0, 0, 0, 0], width, :little) }
      assert_raise(ArgumentError) { BinData::Native.decode_integer_parts("\x00".b, width, :little) }
    end
    [nil, true, "1", :one].each do |width|
      assert_raise(TypeError) { BinData::Native.encode_integer_parts([0, 0, 0, 0], width, :little) }
      assert_raise(TypeError) { BinData::Native.decode_integer_parts("\x00".b, width, :little) }
    end
    if Object.const_defined?(:Float)
      assert_raise(TypeError) { BinData::Native.encode_integer_parts([0, 0, 0, 0], 1.0, :little) }
      assert_raise(TypeError) { BinData::Native.decode_integer_parts("\x00".b, 1.0, :little) }
    end
  end

  assert('native codecs require an explicit supported byte order') do
    [:native, :network, :invalid].each do |order|
      assert_raise(ArgumentError) { BinData::Native.encode_integer_parts([0, 0, 0, 0], 1, order) }
      assert_raise(ArgumentError) { BinData::Native.decode_integer_parts("\x00".b, 1, order) }
    end
    [nil, true, "little", 1].each do |order|
      assert_raise(TypeError) { BinData::Native.encode_integer_parts([0, 0, 0, 0], 1, order) }
      assert_raise(TypeError) { BinData::Native.decode_integer_parts("\x00".b, 1, order) }
    end
  end

  assert('native decoding rejects both short inputs and trailing bytes') do
    [1, 2, 3, 4, 5, 6, 7, 8].each do |width|
      width.times do |length|
        assert_raise(ArgumentError) { BinData::Native.decode_integer_parts("\x00".b * length, width, :little) }
      end
      assert_raise(ArgumentError) { BinData::Native.decode_integer_parts("\x00".b * (width + 1), width, :big) }
    end
    [nil, [], 1, false].each do |bytes|
      assert_raise(TypeError) { BinData::Native.decode_integer_parts(bytes, 1, :little) }
    end
  end
end
