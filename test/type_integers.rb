# Public descriptor/record/scalar behavior, with independently specified bytes.
module BinDataIntegerTypesTests
  class FragmentReader
    attr_reader :position

    def initialize(bytes)
      @bytes, @position = bytes, 0
    end

    def read(count)
      return ''.b if count == 0
      return nil if @position == @bytes.bytesize
      result = @bytes.byteslice(@position, 1)
      @position += 1
      result
    end
  end

  class FragmentWriter
    attr_reader :bytes

    def initialize
      @bytes = ''.b
    end

    def write(bytes)
      @bytes << bytes.byteslice(0, 1)
      1
    end
  end

  class InvalidWriter
    def initialize(result); @result = result; end
    def write(bytes); @result; end
  end
end

assert('named wider record integers preserve ordinary getters and independent bytes') do
  klass = Class.new(BinData::Record) do
    uint24le :identifier
    int48be :adjustment
    uint128be :token
  end
  values = {
    :identifier => 0xabcdef,
    :adjustment => -0x123456789abc,
    :token => 0x0123456789abcdef0123456789abcdef
  }
  bytes = "\xef\xcd\xab\xed\xcb\xa9\x87\x65\x44".b +
          "\x01\x23\x45\x67\x89\xab\xcd\xef\x01\x23\x45\x67\x89\xab\xcd\xef".b
  object = klass.new(values)
  assert_true object.identifier.is_a?(::Integer)
  assert_equal values, object.snapshot
  assert_equal bytes, object.to_binary_s
  assert_equal 25, object.num_bytes
  assert_equal values, klass.read_exact(bytes).snapshot
end

assert('generic record integer types cover widths beyond the named type catalog') do
  klass = Class.new(BinData::Record) do
    endian :big
    integer :wide, :bits => 256
    integer :signed_value, :bits => 72, :signed => true, :endian => :little
  end
  bytes = "\x00".b * 29 + "\xab\xcd\xef".b + "\xfe".b + "\xff".b * 8
  object = klass.new(:wide => 0xabcdef, :signed_value => -2)
  assert_equal bytes, object.to_binary_s
  assert_equal({:wide => 0xabcdef, :signed_value => -2}, klass.read_exact(bytes).snapshot)
  assert_equal 256, klass.fields[0].bits
  assert_equal 72, klass.fields[1].bits
  assert_true klass.fields[1].signed
end

assert('record overflow defaults allow explicit per-field strict and saturation overrides') do
  klass = Class.new(BinData::Record) do
    overflow :wrap
    uint8 :wrapped
    int8 :signed_value
    uint8 :clamped, :overflow => :saturate
    uint8 :strict_value, :overflow => :raise
  end
  object = klass.new(:wrapped => 261, :signed_value => 130, :clamped => 1000, :strict_value => 7)
  expected = {:wrapped => 5, :signed_value => -126, :clamped => 255, :strict_value => 7}
  assert_equal expected, object.snapshot
  assert_equal "\x05\x82\xff\x07".b, object.to_binary_s
  assert_raise(RangeError) { object.strict_value = 256 }
  assert_equal 7, object.strict_value
  object.wrapped = -1
  assert_equal 255, object.wrapped
  strict = Class.new(BinData::Record) { uint8 :number }
  assert_raise(RangeError) { strict.new(:number => 256) }
end

assert('inherited overflow policies preserve existing fields and independent child schemas') do
  parent = Class.new(BinData::Record) do
    overflow :wrap
    uint8 :first
  end
  child = Class.new(parent) do
    overflow :saturate
    uint8 :second
  end
  sibling = Class.new(parent) { uint8 :second }
  assert_equal "\x2c".b, parent.new(:first => 300).to_binary_s
  assert_equal "\x2c\xff".b, child.new(:first => 300, :second => 300).to_binary_s
  assert_equal "\x2c\x2c".b, sibling.new(:first => 300, :second => 300).to_binary_s
  assert_equal 1, parent.fields.length
  assert_equal 2, child.fields.length
  assert_true parent.fields.frozen?
  assert_raise(BinData::SchemaError) { parent.overflow(:saturate) }
  assert_raise(BinData::SchemaError) { child.uint8(:third) }
end

assert('integer assignment normalization agrees between accessors snapshots and wire values') do
  klass = Class.new(BinData::Record) do
    overflow :wrap
    uint24be :positive
    int24le :negative
  end
  object = klass.new
  object[:positive] = -1
  object.negative = -8388609
  assert_equal 16777215, object.positive
  assert_equal 8388607, object[:negative]
  assert_equal({:positive => 16777215, :negative => 8388607}, object.snapshot)
  assert_equal "\xff\xff\xff\xff\xff\x7f".b, object.to_binary_s
  object.assign(:positive => 16777216, :negative => 8388608)
  assert_equal({:positive => 0, :negative => -8388608}, object.snapshot)
  assert_equal "\x00\x00\x00\x00\x00\x80".b, object.to_binary_s
end

assert('lazy initial integer values are normalized before getters and snapshots expose them') do
  klass = Class.new(BinData::Record) do
    overflow :wrap
    uint8 :unsigned_value, :initial_value => -> { 300 }
    int8 :signed_value, :initial_value => 200
    uint8 :clamped, :initial_value => -1, :overflow => :saturate
  end
  object = klass.new
  assert_equal 44, object.unsigned_value
  assert_equal(-56, object.signed_value)
  assert_equal({:unsigned_value => 44, :signed_value => -56, :clamped => 0}, object.snapshot)
  assert_equal "\x2c\xc8\x00".b, object.to_binary_s
  object.unsigned_value = 2
  assert_equal 2, object.unsigned_value
  assert_equal 44, klass.new.unsigned_value
end

assert('computed integer normalization is consistent during encoding and validation of reads') do
  klass = Class.new(BinData::Record) do
    uint16le :source
    uint8 :derived, :value => -> { source + 256 }, :overflow => :wrap
    uint8 :clamped, :value => -> { source + 256 }, :overflow => :saturate
  end
  object = klass.new(:source => 5)
  assert_equal 5, object.derived
  assert_equal 255, object.clamped
  assert_equal({:source => 5, :derived => 5, :clamped => 255}, object.snapshot)
  assert_equal "\x05\x00\x05\xff".b, object.to_binary_s
  assert_equal object.snapshot, klass.read_exact("\x05\x00\x05\xff".b).snapshot
  assert_raise(BinData::DecodeError) { klass.read_exact("\x05\x00\x06\xff".b) }
  assert_raise(ArgumentError) { object.derived = 0 }
  object.source = 258
  assert_equal 2, object.derived
  assert_equal "\x02\x01\x02\xff".b, object.to_binary_s
end

assert('mutable integer arrays normalize edited values before getters snapshots and encoding') do
  klass = Class.new(BinData::Record) do
    array :items, :type => [:uint24be, {:overflow => :wrap}], :initial_length => 2
    array :nested, :type => [:array, {
      :type => [:int8, {:overflow => :saturate}], :initial_length => 2
    }], :initial_length => 1
    array :buffered, :type => [:buffer, {
      :type => [:uint8, {:overflow => :wrap}], :length => 1
    }], :initial_length => 1
  end
  object = klass.new(:items => [0x1123456, -1], :nested => [[1, 2]], :buffered => [1])
  assert_equal [0x123456, 0xffffff], object.items
  retained = object.items
  retained[0] = (1 << 128) + 7
  object.nested[0][0] = 1000
  object.nested[0][1] = -1000
  object.buffered[0] = 300
  assert_equal [7, 0xffffff], object.items
  assert_equal [44], object.buffered
  expected = {:items => [7, 0xffffff], :nested => [[127, -128]], :buffered => [44]}
  assert_equal expected, object.snapshot
  assert_equal "\x00\x00\x07\xff\xff\xff\x7f\x80\x2c".b, object.to_binary_s
  assert_equal 7, retained[0]
end

assert('strict array mutations and byte or element counts never wrap implicitly') do
  strict = Class.new(BinData::Record) do
    array :items, :type => :uint8, :initial_length => 1
  end
  object = strict.new(:items => [1])
  object.items[0] = 256
  assert_raise(RangeError) { object.items }
  assert_raise(RangeError) { object.snapshot }
  assert_raise(RangeError) { object.to_binary_s }
  unbounded = Class.new(BinData::Record) do
    overflow :wrap
    array :items, :type => :uint8, :initial_length => -> { 1 << 40 }
  end
  assert_raise(BinData::LimitError) { unbounded.new.items }
  mismatched = Class.new(BinData::Record) do
    overflow :wrap
    string :bytes, :length => 256
  end
  assert_raise(BinData::EncodeError) { mismatched.new(:bytes => ''.b).to_binary_s }
end

assert('named standalone integers share exact codecs and expose scalar value operations') do
  object = BinData::Uint24le.new(0xabcdef)
  assert_equal 0xabcdef, object.value
  assert_equal 0xabcdef, object.snapshot
  assert_equal 0xabcdef, object.to_i
  assert_equal "\xef\xcd\xab".b, object.to_binary_s
  assert_equal 3, object.num_bytes
  assert_true object == 0xabcdef
  assert_true object == BinData::Uint24le.new(0xabcdef)
  assert_false object == 1
  assert_equal 24, object.descriptor.bits
  assert_true object.descriptor.frozen?
  assert_true object.descriptor.options.frozen?
  assert_equal 0xabcdef, BinData::Uint24le.read_exact("\xef\xcd\xab".b).value
end

assert('generic standalone Uint and Int support bounded widths beyond native integers') do
  unsigned = BinData::Uint.new(:bits => 256, :endian => :big)
  maximum = (1 << 256) - 1
  assert_true unsigned.assign(maximum).equal?(unsigned)
  assert_equal "\xff".b * 32, unsigned.to_binary_s
  assert_equal maximum, unsigned.snapshot
  assert_equal maximum, BinData::Uint.read_exact("\xff".b * 32, :bits => 256, :endian => :big).value
  signed = BinData::Int.new(-2, :bits => 72, :endian => :big)
  assert_equal "\xff".b * 8 + "\xfe".b, signed.to_binary_s
  assert_equal(-2, BinData::Int.read_exact("\xff".b * 8 + "\xfe".b, :bits => 72, :endian => :big).value)
  assert_raise(RangeError) { unsigned.assign(1 << 256) }
  assert_equal maximum, unsigned.value
end

assert('standalone overflow policies normalize assignments lazy defaults and computed values') do
  wrapped = BinData::Uint24le.new(-1, :overflow => :wrap)
  assert_equal 0xffffff, wrapped.value
  assert_equal "\xff\xff\xff".b, wrapped.to_binary_s
  wrapped.value = 0x1000007
  assert_equal 7, wrapped.snapshot
  assert_equal "\x07\x00\x00".b, wrapped.to_binary_s
  clamped = BinData::Int8.new(1000, :overflow => :saturate)
  assert_equal 127, clamped.value
  assert_equal "\x7f".b, clamped.to_binary_s
  initial = BinData::Uint8.new(:initial_value => 300, :overflow => :wrap)
  computed = BinData::Uint8.new(:value => -> { 300 }, :overflow => :wrap)
  [initial, computed].each do |object|
    assert_equal 44, object.value
    assert_equal 44, object.snapshot
    assert_equal "\x2c".b, object.to_binary_s
  end
  assert_raise(ArgumentError) { computed.assign(1) }
  assert_equal 44, BinData::Uint8.read_exact("\x2c".b, :value => 300, :overflow => :wrap).value
  assert_raise(BinData::DecodeError) { computed.read_exact("\x2d".b) }
end

assert('standalone clear resets assignment state and restores normalized initial values') do
  object = BinData::Uint8.new(:initial_value => 300, :overflow => :wrap)
  assert_true object.clear?
  assert_equal 44, object.value
  assert_true object.clear?
  assert_true object.assign(511).equal?(object)
  assert_equal 255, object.value
  assert_false object.clear?
  assert_true object.clear.equal?(object)
  assert_true object.clear?
  assert_equal 44, object.value
  object.read_exact("\x07".b)
  assert_false object.clear?
  assert_equal 7, object.value
  assert_equal 0, BinData::Uint24le.new(123).clear.value
end

assert('standalone failed reads preserve the previous value and successful reads return self') do
  object = BinData::Uint24le.new(0x112233)
  assert_raise(BinData::TruncatedError) { object.read("\x01".b) }
  assert_equal 0x112233, object.value
  assert_raise(BinData::DecodeError) { object.read_exact("\x01\x02\x03\x04".b) }
  assert_equal 0x112233, object.value
  assert_true object.read("\x56\x34\x12tail".b).equal?(object)
  assert_equal 0x123456, object.value
  checked = BinData::Uint8.new(7, :assert => ->(number) { number < 10 })
  assert_raise(BinData::DecodeError) { checked.read_exact("\x0b".b) }
  assert_equal 7, checked.value
  checked.assign(11)
  assert_raise(BinData::EncodeError) { checked.to_binary_s }
end

assert('standalone primitives handle fragmented streams and reject stalled writes') do
  reader = BinDataIntegerTypesTests::FragmentReader.new("\xef\xcd\xabtail".b)
  object = BinData::Uint24le.read(reader)
  assert_equal 0xabcdef, object.value
  assert_equal 3, reader.position
  writer = BinDataIntegerTypesTests::FragmentWriter.new
  assert_true object.write(writer).equal?(object)
  assert_equal "\xef\xcd\xab".b, writer.bytes
  [0, -1, nil, 4].each do |count|
    assert_raise(BinData::EncodeError) { object.write(BinDataIntegerTypesTests::InvalidWriter.new(count)) }
  end
  assert_raise(TypeError) { object.write(''.b) }
  assert_raise(TypeError) { object.read_exact(reader) }
end

assert('standalone fixed strings retain binary bytes and detached snapshots') do
  object = BinData::String.new("A\x00B".b, :length => 3)
  assert_equal "A\x00B".b, object.value
  assert_equal "A\x00B".b, object.to_binary_s
  copy = object.snapshot
  copy << 'C'
  assert_equal "A\x00B".b, object.value
  assert_equal "A\x00B".b, BinData::String.read_exact("A\x00B".b, :read_length => 3).value
  assert_raise(TypeError) { object.to_i }
  assert_raise(BinData::EncodeError) { BinData::String.new('x', :length => 2).to_binary_s }
  assert_raise(BinData::TruncatedError) { BinData::String.read_exact('x', :length => 2) }
  object.assign("\xc3\xa9\xff".b)
  assert_equal 3, object.value.bytesize
  assert_equal "\xc3\xa9\xff".b, object.to_binary_s
end

assert('standalone zero-terminated strings enforce terminators and maximum lengths') do
  object = BinData::Stringz.new('Hi', :max_length => 4)
  assert_equal "Hi\x00".b, object.to_binary_s
  assert_equal 3, object.num_bytes
  assert_equal 'Hi', BinData::Stringz.read_exact("Hi\x00".b, :max_length => 4).value
  assert_raise(BinData::TruncatedError) { BinData::Stringz.read('Hi', :max_length => 4) }
  assert_raise(BinData::EncodeError) { BinData::Stringz.new("A\x00B".b).to_binary_s }
  assert_raise(BinData::EncodeError) { BinData::Stringz.new('ABCD', :max_length => 4).to_binary_s }
  assert_raise(BinData::DecodeError) { BinData::Stringz.read("ABCD\x00".b, :max_length => 4) }
end

assert('integer descriptor validation rejects ambiguous and unsupported schema parameters') do
  [-8, 0, 7, 129, 65_544, 1 << 40].each do |bits|
    assert_raise(BinData::SchemaError) { BinData.type(:integer, :bits => bits, :endian => :little) }
  end
  assert_raise(BinData::SchemaError) { BinData.type(:integer, :bits => 24) }
  assert_raise(BinData::SchemaError) { BinData.type(:uint24le, :bits => 32) }
  assert_raise(BinData::SchemaError) { BinData.type(:int24be, :signed => false) }
  assert_raise(BinData::SchemaError) { BinData.type(:uint24le, :endian => :big) }
  assert_raise(BinData::SchemaError) { BinData.type(:uint8, :overflow => :truncate) }
  assert_raise(BinData::SchemaError) { BinData.type(:uint8, :typo => true) }
  assert_raise(BinData::SchemaError) { BinData.type(:uint, :bits => 24, :endian => :big, :signed => true) }
  assert_raise(BinData::SchemaError) { BinData.type(:int, :bits => 24, :endian => :big, :signed => false) }
  [nil, false].each do |order|
    assert_raise(BinData::SchemaError) do
      BinData.type(:uint24, {:endian => order}, {:endian => :little})
    end
  end
  assert_raise(BinData::SchemaError) { BinData::Uint.new(:bits => 24, :endian => :big, :signed => true) }
  assert_raise(BinData::SchemaError) { BinData::String.new(:length => :missing) }
end

assert('prepared descriptors are reusable by fields arrays and standalone type classes') do
  descriptor = BinData.type(:uint24le, :overflow => :wrap)
  klass = Class.new(BinData::Record)
  klass.field(descriptor, :first)
  klass.array(:items, :type => descriptor, :initial_length => 1)
  klass.field(BinData::Int24be, :last)
  object = klass.new(:first => -1, :items => [0x1000007], :last => -2)
  assert_true klass.fields[0].descriptor.equal?(descriptor)
  assert_true klass.fields[1].type.equal?(descriptor)
  assert_equal({:first => 0xffffff, :items => [7], :last => -2}, object.snapshot)
  assert_equal "\xff\xff\xff\x07\x00\x00\xff\xff\xfe".b, object.to_binary_s
  assert_raise(BinData::SchemaError) { BinData.type(descriptor, :overflow => :saturate) }
  object.first = BinData::Uint24le.new(3)
  assert_equal 3, object.first
end

assert('integer byte budgets are enforced before invoking the encoding codec') do
  class << BinData::Codec
    alias __integer_type_test_encode encode_integer
    def encode_integer(*args)
      $bindata_integer_type_codec_calls += 1
      __integer_type_test_encode(*args)
    end
  end
  begin
    $bindata_integer_type_codec_calls = 0
    scalar = BinData::Uint.new(1, :bits => 256, :endian => :little)
    assert_raise(BinData::LimitError) { scalar.to_binary_s(:max_bytes => 31) }
    assert_equal 0, $bindata_integer_type_codec_calls
    klass = Class.new(BinData::Record) do
      uint8 :tag
      integer :wide, :bits => 256, :endian => :little
    end
    object = klass.new(:tag => 1, :wide => 1)
    assert_raise(BinData::LimitError) { object.to_binary_s(:max_bytes => 32) }
    assert_equal 1, $bindata_integer_type_codec_calls
    assert_equal "\x01".b + "\x00".b * 31, scalar.to_binary_s(:max_bytes => 32)
    assert_equal 2, $bindata_integer_type_codec_calls
    assert_raise(BinData::LimitError) do
      BinData::Uint.read_exact("\x00".b * 32, {:bits => 256, :endian => :little}, {:max_bytes => 31})
    end
  ensure
    class << BinData::Codec
      alias encode_integer __integer_type_test_encode
      remove_method :__integer_type_test_encode
    end
  end
end
