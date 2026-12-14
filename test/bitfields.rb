# Literal wire fixtures and shared-runtime checks for bit-aligned fields.
module BinDataBitTests
  class Stream
    attr_reader :offset, :calls
    def initialize(bytes)
      @bytes, @offset, @calls = bytes, 0, []
    end
    def read(count)
      @calls << count
      return nil if @offset >= @bytes.bytesize
      result = @bytes.byteslice(@offset, 1)
      @offset += 1
      result
    end
  end

  def self.exact(expected, actual)
    assert_equal expected.to_s, actual.to_s
  end
end

assert('big-order bit fields cross byte boundaries with an independent signed fixture') do
  klass = Class.new(BinData::Record) do
    bit3 :prefix
    bit9 :middle
    sbit5 :delta
  end
  values = {:prefix => 5, :middle => 0x12f, :delta => -7}
  bytes = "\xb2\xfc\x80".b
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal 3, klass.new(values).num_bytes
  assert_raise(BinData::TruncatedError) { klass.read_exact(bytes.byteslice(0, 2)) }
end

assert('little-order bit fields cross byte boundaries with an independent signed fixture') do
  klass = Class.new(BinData::Record) do
    bit3le :prefix
    bit9le :middle
    sbit5le :delta
  end
  values = {:prefix => 5, :middle => 0x12f, :delta => -7}
  bytes = "\x7d\x99\x01".b
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
end

assert('byte endian and bit order are independent and changes align predictably') do
  klass = Class.new(BinData::Record) do
    endian :little
    bit3 :first
    bit5 :second
    uint16 :word
    bit3le :third
    bit5le :fourth
  end
  values = {:first => 5, :second => 19, :word => 0x1234, :third => 5, :fourth => 19}
  bytes = "\xb3\x34\x12\x9d".b
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
  switching = Class.new(BinData::Record) do
    bit3 :first
    bit3le :second
    bit2le :third
    uint8 :byte
    bit4be :fourth
    bit4 :fifth
  end
  values = {:first => 5, :second => 5, :third => 2, :byte => 0xaa, :fourth => 10, :fifth => 3}
  bytes = "\xa0\x15\xaa\xa3".b
  assert_equal bytes, switching.new(values).to_binary_s
  assert_equal values, switching.read_exact(bytes).snapshot
end

assert('nested records and arrays continue their enclosing bit stream without padding') do
  inner = Class.new(BinData::Record) { bit3 :value }
  klass = Class.new(BinData::Record) do
    bit2 :prefix
    record :nested, :type => inner
    array :items, :type => :bit2, :initial_length => 2
    uint8 :suffix
  end
  values = {:prefix => 2, :nested => {:value => 5}, :items => [1, 3], :suffix => 0x42}
  bytes = "\xab\x80\x42".b
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
end

assert('dynamic widths evaluate field symbols and procs for signed and unsigned values') do
  klass = Class.new(BinData::Record) do
    uint8 :width
    bit :number, :nbits => :width
    sbit :delta, :bits => -> { width + 1 }
  end
  values = {:width => 3, :number => 5, :delta => -3}
  bytes = "\x03\xba".b
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
  generic = Class.new(BinData::Record) do
    bitfield :number, :bits => 3, :bit_order => :little
    bitfield :delta, :nbits => 5, :signed => true, :endian => :little
  end
  assert_equal "\xcd".b, generic.new(:number => 5, :delta => -7).to_binary_s
  assert_equal({:number => 5, :delta => -7}, generic.read_exact("\xcd".b).snapshot)
end

assert('dynamic bit widths re-normalize retained field and array values') do
  klass = Class.new(BinData::Record) do
    overflow :wrap
    uint8 :width
    bit :number, :nbits => :width
    array :items, :type => [:bit, {:nbits => :width}], :initial_length => 2
  end
  object = klass.new(:width => 5, :number => 27, :items => [17, 31])
  retained = object.items
  object.width = 3
  assert_equal 3, object.number
  assert_equal [1, 7], object.items
  assert_equal [1, 7], retained
  assert_equal "\x03\x67\x80".b, object.to_binary_s
  strict = Class.new(BinData::Record) do
    uint8 :width
    bit :number, :nbits => :width
  end.new(:width => 5, :number => 27)
  strict.width = 3
  assert_raise(RangeError) { strict.number }
  assert_raise(RangeError) { strict.to_binary_s }
end

assert('bit overflow defaults and overrides agree on getters snapshots and bytes') do
  klass = Class.new(BinData::Record) do
    overflow :wrap
    bit3 :wrapped
    sbit3 :negative
    bit2 :clamped, :overflow => :saturate
  end
  object = klass.new(:wrapped => 13, :negative => 6, :clamped => 99)
  assert_equal({:wrapped => 5, :negative => -2, :clamped => 3}, object.snapshot)
  assert_equal "\xbb".b, object.to_binary_s
  object.wrapped = -1
  object.negative = -5
  object.clamped = -1
  assert_equal({:wrapped => 7, :negative => 3, :clamped => 0}, object.snapshot)
  assert_equal "\xec".b, object.to_binary_s
  assert_raise(RangeError) { BinData::Bit3.new(8) }
  assert_raise(RangeError) { BinData::Bit3.new(-1) }
  assert_raise(RangeError) { BinData::Sbit3.new(4) }
  assert_raise(RangeError) { BinData::Sbit3.new(-5) }
  assert_equal(-4, BinData::Sbit3.new(-9, :overflow => :saturate).snapshot)
  assert_equal 3, BinData::Sbit3.new(9, :overflow => :saturate).snapshot
end

assert('computed and asserted bit fields use normalized numeric values') do
  klass = Class.new(BinData::Record) do
    bit3 :input
    bit3 :derived, :value => -> { input + 8 }, :overflow => :wrap
    bit2 :marker, :assert => 2, :initial_value => 2
  end
  object = klass.new(:input => 5)
  assert_equal 5, object.derived
  assert_equal "\xb6".b, object.to_binary_s
  assert_equal object.snapshot, klass.read_exact("\xb6".b).snapshot
  assert_raise(BinData::DecodeError) { klass.read_exact("\xb2".b) }
  assert_raise(BinData::DecodeError) { klass.read_exact("\xb7".b) }
  assert_raise(ArgumentError) { object.derived = 0 }
end

assert('standalone bit classes support fixed dynamic signed and explicit order forms') do
  assert_equal "\xa0".b, BinData::Bit3.new(5).to_binary_s
  assert_equal "\x05".b, BinData::Bit3le.new(5).to_binary_s
  assert_equal "\xa0".b, BinData::Bit3be.new(5).to_binary_s
  assert_equal "\xc8".b, BinData::Sbit5.new(-7).to_binary_s
  assert_equal "\x19".b, BinData::Sbit5le.new(-7).to_binary_s
  assert_equal "\xa0".b, BinData::Bit.new(5, :nbits => 3).to_binary_s
  assert_equal "\x05".b, BinData::BitLe.new(5, :bits => 3).to_binary_s
  assert_equal "\x19".b, BinData::SbitLe.new(-7, :nbits => 5).to_binary_s
  assert_equal(-7, BinData::SbitBe.read_exact("\xc8".b, :bits => 5).snapshot)
  assert_equal 5, BinData::Bit3.read_exact("\xbf".b).snapshot
  assert_equal 1, BinData::Bit3.new(5).num_bytes
  assert_true BinData::Bit129.equal?(BinData::Bit129)
end

assert('one-bit signed values and integer-only inputs have explicit semantics') do
  assert_equal "\x80".b, BinData::Sbit1.new(-1).to_binary_s
  assert_equal(-1, BinData::Sbit1.read_exact("\xff".b).snapshot)
  assert_equal 0, BinData::Sbit1.read_exact("\x00".b).snapshot
  assert_equal(-1, BinData::Sbit1.new(1, :overflow => :wrap).snapshot)
  assert_raise(RangeError) { BinData::Sbit1.new(1) }
  assert_raise(TypeError) { BinData::Bit1.new(true) }
  assert_raise(TypeError) { BinData::Bit3.new(1.0) }
end

assert('standalone dynamic widths normalize cached values when the expression changes') do
  width = 5
  wrapped = BinData::Bit.new(27, :nbits => -> { width }, :overflow => :wrap)
  strict = BinData::Bit.new(27, :nbits => -> { width })
  width = 3
  assert_equal 3, wrapped.value
  assert_equal 3, wrapped.snapshot
  assert_equal "\x60".b, wrapped.to_binary_s
  assert_raise(RangeError) { strict.value }
  assert_raise(RangeError) { strict.to_binary_s }
end

assert('arbitrary bit widths preserve exact values across native integer boundaries') do
  [1, 3, 7, 9, 31, 32, 33, 63, 64, 65, 127, 129, 257].each do |width|
    maximum = (1 << width) - 1
    magnitude = 1 << (width - 1)
    minimum = BinData::Codec.negate_integer(magnitude)
    [:big, :little].each do |order|
      unsigned = BinData::Bit.new(maximum, :nbits => width, :bit_order => order)
      decoded = BinData::Bit.read_exact(unsigned.to_binary_s, :nbits => width, :bit_order => order)
      BinDataBitTests.exact(maximum, decoded.snapshot)
      signed = BinData::Sbit.new(minimum, :nbits => width, :bit_order => order)
      decoded = BinData::Sbit.read_exact(signed.to_binary_s, :nbits => width, :bit_order => order)
      BinDataBitTests.exact(minimum, decoded.snapshot)
      assert_equal (width + 7) / 8, signed.num_bytes
      wrapped = BinData::Bit.new((1 << (width + 65)) + 3, :nbits => width, :overflow => :wrap)
      BinDataBitTests.exact(width == 1 ? 1 : 3, wrapped.snapshot)
      wrapped = BinData::Sbit.new(-magnitude - 1, :nbits => width, :overflow => :wrap)
      BinDataBitTests.exact(magnitude - 1, wrapped.snapshot)
    end
  end
end

assert('wide non-byte-aligned signed fixtures have independent leading and trailing bits') do
  positive = (1 << 64) + 3
  assert_equal "\x80".b + "\0".b * 6 + "\x01\x80".b,
               BinData::Bit65.new(positive).to_binary_s
  assert_equal "\x03".b + "\0".b * 7 + "\x01".b,
               BinData::Bit65le.new(positive).to_binary_s
  minimum = BinData::Codec.negate_integer(1 << 64)
  assert_equal "\x80".b + "\0".b * 8, BinData::Sbit65.new(minimum).to_binary_s
  assert_equal "\0".b * 8 + "\x01".b, BinData::Sbit65le.new(minimum).to_binary_s
end

assert('packed wide signed fields preserve exact high bits at nonzero bit offsets') do
  values = {
    :prefix => 5, :identifier => (1 << 128) + 0x1234,
    :adjustment => BinData::Codec.negate_integer((1 << 64) - 7), :suffix => 9
  }
  vectors = [
    [:big, "\xb0".b + "\0".b * 13 + "\x01\x23\x48".b + "\0".b * 7 + "\x3c\x80".b],
    [:little, "\xa5\x91".b + "\0".b * 14 + "\x78".b + "\0".b * 7 + "\x30\x01".b]
  ]
  vectors.each do |entry|
    order, bytes = entry
    klass = Class.new(BinData::Record)
    klass.field(:bit3, :prefix, :bit_order => order)
    klass.field(:bit129, :identifier, :bit_order => order)
    klass.field(:sbit65, :adjustment, :bit_order => order)
    klass.field(:bit4, :suffix, :bit_order => order)
    assert_equal bytes, klass.new(values).to_binary_s
    decoded = klass.read_exact(bytes).snapshot
    values.each { |name, value| BinDataBitTests.exact(value, decoded[name]) }
  end
end

assert('bit descriptors reject invalid fixed metadata and conflicting aliases') do
  [0, -1, 65_537, 1 << 80, 1.5, nil, '3'].each do |width|
    assert_raise(BinData::SchemaError) { BinData.type(:bit, :nbits => width) }
  end
  assert_raise(BinData::SchemaError) { BinData.type(:bit3, :bits => 4) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit3, :bits => nil) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit, :bits => 3, :nbits => 3) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit3, :signed => true) }
  assert_raise(BinData::SchemaError) { BinData.type(:sbit3, :signed => false) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit3le, :bit_order => :big) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit3, :endian => :little, :bit_order => :big) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit3, :bit_order => nil) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit3, :bit_order => :middle) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit3, :overflow => :truncate) }
  assert_raise(BinData::SchemaError) { BinData.type(:bit0) }
  assert_raise(BinData::SchemaError) { BinData.type(:sbit65537le) }
  assert_raise(BinData::SchemaError) { BinData::Bit65537 }
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      bit :value, :nbits => :later
      uint8 :later
    end.new
  end
end

assert('runtime bit widths are bounded before reading or allocating wire bytes') do
  [0, -1, 65_537, 1 << 80, 1.5, nil].each do |width|
    source = BinDataBitTests::Stream.new("\xff".b)
    value = BinData::Bit.new(:nbits => -> { width })
    assert_raise(BinData::DecodeError) { value.read(source) }
    assert_equal [], source.calls
    assert_raise(BinData::EncodeError) { value.to_binary_s }
  end
  value = BinData::Bit.new(1, :nbits => 65_536)
  assert_equal "\0".b * 8191 + "\x01".b, value.to_binary_s
  assert_raise(BinData::LimitError) { value.to_binary_s(:max_bytes => 8191) }
end

assert('bit readers charge shared bytes once and retain the remaining bits at a byte limit') do
  context = BinData::Context.new(:max_bytes => 1)
  reader = BinData::Reader.new("\xb3".b, context)
  assert_equal 5, reader.read_bits(3)
  assert_equal 1, reader.offset
  assert_equal 3, reader.bit_offset
  assert_equal 0, reader.remaining
  assert_true reader.eof?
  assert_equal 1, context.bytes
  assert_equal 19, reader.readbits(5, :big)
  assert_equal 0, reader.bit_offset
  assert_equal 1, context.bytes
  assert_raise(BinData::LimitError) { reader.read_bits(1) }
end

assert('bit writers reserve partial bytes once and pad the final byte with zero bits') do
  context = BinData::Context.new(:max_bytes => 1)
  writer = BinData::Writer.new(context)
  assert_equal 3, writer.write_bits(5, 3)
  assert_equal 1, writer.offset
  assert_equal 3, writer.bit_offset
  assert_equal 1, context.bytes
  writer.writebits(19, 5, :big)
  assert_equal 0, writer.bit_offset
  assert_equal "\xb3".b, writer.bytes
  assert_equal 1, context.bytes
  assert_raise(BinData::LimitError) { writer.write_bits(0, 1) }
  other = BinData::Writer.new(BinData::Context.new({}))
  other.write_bits(5, 3)
  assert_equal "\xa0".b, other.bytes
  assert_equal 0, other.bit_offset
  other.write_bits(3, 2)
  assert_equal "\xa0\xc0".b, other.bytes
end

assert('bit cursor requests preflight full regions and byte budgets before mutation') do
  source = BinDataBitTests::Stream.new("\xff\xff".b)
  context = BinData::Context.new(:max_bytes => 1)
  reader = BinData::Reader.new(source, context)
  assert_raise(BinData::LimitError) { reader.read_bits(9) }
  assert_equal [], source.calls
  assert_equal 0, reader.offset
  bounded = BinData::Reader.new("\xff".b, BinData::Context.new({}))
  assert_equal 7, bounded.read_bits(3)
  assert_raise(BinData::TruncatedError) { bounded.read_bits(6) }
  assert_equal 3, bounded.bit_offset
  assert_equal 31, bounded.read_bits(5)
  writer = BinData::Writer.new(BinData::Context.new({}), :length => 1)
  writer.write_bits(5, 3)
  assert_raise(BinData::EncodeError) { writer.write_bits(0, 6) }
  assert_equal 3, writer.bit_offset
  writer.write_bits(19, 5)
  assert_equal "\xb3".b, writer.bytes
end

assert('bit cursor argument failures preserve the current byte and touch no source') do
  source = BinDataBitTests::Stream.new("\xff".b)
  reader = BinData::Reader.new(source, BinData::Context.new({}))
  assert_raise(ArgumentError) { reader.read_bits(0) }
  assert_raise(ArgumentError) { reader.read_bits(65_537) }
  assert_raise(TypeError) { reader.read_bits(1.5) }
  assert_raise(ArgumentError) { reader.read_bits(1, :middle) }
  assert_raise(TypeError) { reader.read_bits(1, 'big') }
  assert_equal [], source.calls
  writer = BinData::Writer.new(BinData::Context.new({}))
  writer.write_bits(5, 3)
  assert_raise(RangeError) { writer.write_bits(8, 3, :little) }
  assert_raise(RangeError) { writer.write_bits(-1, 3) }
  assert_raise(TypeError) { writer.write_bits(true, 1) }
  assert_equal 3, writer.bit_offset
  writer.write_bits(19, 5)
  assert_equal "\xb3".b, writer.bytes
end

assert('byte reads writes and even zero-length byte operations align partial bits') do
  reader = BinData::Reader.new("\xbf\x42\xe0".b, BinData::Context.new({}))
  assert_equal 5, reader.read_bits(3)
  assert_equal 'B'.b, reader.read(1)
  assert_equal 7, reader.read_bits(3)
  assert_equal ''.b, reader.read(0)
  assert_equal 0, reader.bit_offset
  writer = BinData::Writer.new(BinData::Context.new({}))
  writer.write_bits(5, 3)
  writer.write('B')
  writer.write_bits(7, 3)
  writer.write('')
  writer.write_bits(1, 1)
  assert_equal "\xa0\x42\xe0\x80".b, writer.bytes
end

assert('changing bit order and explicit alignment use the next byte boundary') do
  reader = BinData::Reader.new("\xbf\x1d\xc0".b, BinData::Context.new({}))
  assert_equal 5, reader.read_bits(3, :big)
  assert_equal 5, reader.read_bits(3, :little)
  reader.reset_read_bits
  assert_equal 3, reader.read_bits(2, :big)
  writer = BinData::Writer.new(BinData::Context.new({}))
  writer.write_bits(5, 3, :big)
  writer.write_bits(5, 3, :little)
  writer.flushbits
  writer.write_bits(3, 2, :big)
  assert_equal "\xa0\x05\xc0".b, writer.bytes
end

assert('seeks discard or pad bit state including a seek to the current byte offset') do
  context = BinData::Context.new({})
  reader = BinData::Reader.new("\xbf\xc0".b, context)
  assert_equal 5, reader.read_bits(3)
  reader.seek(0, :current)
  assert_equal 0, reader.bit_offset
  assert_equal 0, context.seeks
  assert_equal 3, reader.read_bits(2)
  reader.seek(0)
  assert_equal 191, reader.read_bits(8)
  assert_equal 3, context.bytes
  writer = BinData::Writer.new(BinData::Context.new({}))
  writer.write_bits(5, 3)
  writer.seek(0)
  writer.write_bits(3, 2, :little)
  writer.seek(0, :current)
  writer.write_bits(1, 1)
  assert_equal "\x03\x80".b, writer.bytes
end

assert('bounded bit regions align at entry and finish without consuming the next region') do
  context = BinData::Context.new({})
  reader = BinData::Reader.new("\xa0\xd7\x42".b, context)
  assert_equal 5, reader.read_bits(3)
  child = reader.subreader(1)
  assert_raise(BinData::CursorError) { reader.read_bits(1) }
  assert_equal 6, child.read_bits(3)
  child.finish
  assert_equal 2, reader.offset
  assert_equal 0, reader.bit_offset
  assert_equal 'B'.b, reader.read(1)
  assert_equal 3, context.bytes
  writer = BinData::Writer.new(BinData::Context.new({}))
  writer.write_bits(5, 3)
  child = writer.subwriter(1)
  child.write_bits(6, 3)
  child.finish
  writer.write('B')
  assert_equal "\xa0\xc0\x42".b, writer.bytes
end

assert('bit region close and padded finish preserve only bytes belonging to the region') do
  writer = BinData::Writer.new(BinData::Context.new({}))
  child = writer.subwriter(2)
  child.write_bits(5, 3)
  assert_raise(BinData::EncodeError) { child.finish }
  assert_equal 3, child.bit_offset
  child.finish(:exact => false)
  writer.write('Z')
  assert_equal "\xa0\0Z".b, writer.bytes
  reader = BinData::Reader.new("\xb7AZ".b, BinData::Context.new({}))
  child = reader.subreader(2)
  assert_equal 5, child.read_bits(3)
  child.close
  assert_equal 'AZ'.b, reader.read_remaining
  assert_raise(BinData::CursorError) { child.read_bits(1) }
end

assert('bit readers account for truncated forward streams without leaking beyond explicit bounds') do
  source = BinDataBitTests::Stream.new("\xff".b)
  context = BinData::Context.new({})
  reader = BinData::Reader.new(source, context, :length => 2)
  assert_raise(BinData::TruncatedError) { reader.read_bits(9) }
  assert_equal 1, reader.offset
  assert_equal 1, context.bytes
  source = BinDataBitTests::Stream.new("\xffZ".b)
  reader = BinData::Reader.new(source, BinData::Context.new({}), :length => 1)
  assert_equal 7, reader.read_bits(3)
  assert_raise(BinData::TruncatedError) { reader.read_bits(6) }
  assert_equal 1, source.offset
  assert_equal [1], source.calls
  assert_equal 31, reader.read_bits(5)
end
