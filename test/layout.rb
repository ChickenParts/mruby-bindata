# Independent byte fixtures for explicit padding and byte/bit layout positions.
module BinDataLayoutTests
  class ForwardStream
    attr_reader :offset, :calls
    def initialize(bytes)
      @bytes, @offset, @calls = bytes, 0, []
    end
    def read(count)
      @calls << count
      return nil if @offset >= @bytes.bytesize
      value = @bytes.byteslice(@offset, count)
      @offset += value.bytesize
      value
    end
  end

  class RelativePadding < BinData::Skip
    mandatory_parameter :distance
    default_parameter :to_rel_offset => :distance
  end

  class AlignedOctet < BinData::Uint8
    mandatory_parameter :spacing
    default_parameter :byte_align => :spacing, :pad_byte => 0x66
  end
end

assert('skip declarations take precedence over host helpers in every compound DSL') do
  primitive = Class.new(BinData::Primitive) do
    uint8 :octet
    skip :length => 1
    def get; octet; end
    def set(value); self.octet = value; end
  end
  padding_choice = Class.new(BinData::Choice) do
    skip 1, :length => 2
    uint8 2
  end
  klass = Class.new(BinData::Record) do
    field primitive, :number
    array :items, :initial_length => 2 do
      skip :length => 1
      uint8 :octet
    end
    choice :reserved, :selection => 1 do
      skip 1, :length => 2
      uint8 2
    end
  end
  values = {:number => 5, :items => [{:octet => 1}, {:octet => 2}], :reserved => ''.b}
  bytes = "\x05\0\0\x01\0\x02\0\0".b
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal "\0\0".b, padding_choice.new(''.b, :selection => 1).to_binary_s
  assert_equal ''.b, padding_choice.read_exact('ab', :selection => 1).snapshot
end

assert('fixed named and unnamed skip writes zeros and consumes arbitrary input padding') do
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    skip :reserved, :length => 2
    skip :length => 1
    uint8 :suffix
  end
  object = klass.new(:prefix => 0x12, :suffix => 0x34)
  assert_equal "\x12\0\0\0\x34".b, object.to_binary_s
  assert_equal 5, object.num_bytes
  assert_equal({:prefix => 0x12, :reserved => ''.b, :suffix => 0x34}, object.snapshot)
  assert_equal object.snapshot, klass.read_exact("\x12XYZ\x34".b).snapshot
  assert_equal [:prefix, :reserved, :suffix], object.field_names
  assert_raise(BinData::TruncatedError) { klass.read_exact("\x12\0\0\x34".b) }
  assert_raise(TypeError) { object.reserved = 'payload' }
end

assert('dynamic skip lengths resolve earlier fields and parameterized standalone classes') do
  klass = Class.new(BinData::Record) do
    uint8 :count
    skip :length => :count, :pad_byte => lambda { count + 0x80 }
    uint8 :suffix
  end
  bytes = "\x02\x82\x82\x7f".b
  assert_equal bytes, klass.new(:count => 2, :suffix => 0x7f).to_binary_s
  assert_equal({:count => 2, :suffix => 0x7f}, klass.read_exact(bytes).snapshot)
  padding = BinDataLayoutTests::RelativePadding.new(:distance => 3, :pad_byte => 0xcc)
  assert_equal "\xcc\xcc\xcc".b, padding.to_binary_s
  assert_equal ''.b, BinDataLayoutTests::RelativePadding.read_exact('abc', :distance => 3).snapshot
end

assert('byte_align writes literal zero padding and defaults to ignoring read contents') do
  klass = Class.new(BinData::Record) do
    uint8 :tag
    uint16be :number, :byte_align => 4
    uint8 :tail
  end
  object = klass.new(:tag => 0x11, :number => 0x2233, :tail => 0x44)
  assert_equal "\x11\0\0\0\x22\x33\x44".b, object.to_binary_s
  assert_equal object.snapshot, klass.read_exact("\x11abc\x22\x33\x44".b).snapshot
  assert_equal 4, object.field_offset(:number)
  assert_equal 32, object.field_bit_offset(:number)
  assert_equal 6, object.field_offset(:tail)
  assert_equal 7, object.num_bytes
end

assert('explicit align supports non-power-of-two boundaries and an exact fill byte') do
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    align :boundary => 3, :pad_byte => 0xff, :verify_padding => true
    uint8 :middle
    align :boundary => 3, :pad_byte => 0x5a, :verify_padding => true
    uint8 :suffix
  end
  object = klass.new(:prefix => 1, :middle => 2, :suffix => 3)
  bytes = "\x01\xff\xff\x02ZZ\x03".b
  assert_equal bytes, object.to_binary_s
  assert_equal object.snapshot, klass.read_exact(bytes).snapshot
  assert_raise(BinData::DecodeError) { klass.read_exact("\x01\xff\0\x02ZZ\x03".b) }
  assert_equal [:prefix, :middle, :suffix], object.field_names
end

assert('byte_align padding verification is explicit and supports dynamic boundary and fill') do
  klass = Class.new(BinData::Record) do
    uint8 :boundary
    uint8 :fill
    uint8 :value, :byte_align => :boundary, :pad_byte => :fill, :verify_padding => true
  end
  bytes = "\x04\xa5\xa5\xa5\x23".b
  assert_equal bytes, klass.new(:boundary => 4, :fill => 0xa5, :value => 0x23).to_binary_s
  assert_equal 0x23, klass.read_exact(bytes).value
  assert_raise(BinData::DecodeError) { klass.read_exact("\x04\xa5\0\xa5\x23".b) }
  assert_raise(BinData::EncodeError) { klass.new(:boundary => 0, :fill => 0, :value => 1).to_binary_s }
  assert_raise(BinData::DecodeError) { klass.read_exact("\0\0\x01".b) }
end

assert('byte_align is relative to each nested record at a nonzero cursor offset') do
  inner = Class.new(BinData::Record) do
    uint8 :tag
    uint8 :number, :byte_align => 4, :pad_byte => 0x7e
  end
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    record :child, :type => inner
    uint8 :suffix
  end
  values = {:prefix => 0x10, :child => {:tag => 0x20, :number => 0x30}, :suffix => 0x40}
  bytes = "\x10\x20~~~\x30\x40".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  decoded = klass.read_exact(bytes)
  assert_equal values, decoded.snapshot
  assert_equal 1, decoded.child.abs_offset
  assert_equal 1, decoded.child.rel_offset
  assert_equal 4, decoded.child.field_offset(:number)
  assert_equal 5, decoded.child.field_offset(:number, :absolute => true)
  reader = BinData::Reader.new('zz' + bytes, BinData::Context.new({}))
  reader.skip(2)
  shifted = klass.read(reader)
  assert_equal 2, shifted.abs_offset
  assert_equal 3, shifted.child.abs_offset
  assert_equal 7, shifted.child.field_offset(:number, :absolute => true)
  assert_equal 4, shifted.child.field_offset(:number)
  assert_equal 9, reader.offset
end

assert('parameterized scalar alignment and skip retain the containing record origin') do
  inner = Class.new(BinData::Record) do
    uint8 :spacing
    field BinDataLayoutTests::AlignedOctet, :number, :spacing => :spacing
    field BinDataLayoutTests::RelativePadding, :distance => 6, :pad_byte => 0x77
    uint8 :tail
  end
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    record :child, :type => inner
  end
  values = {:prefix => 1, :child => {:spacing => 3, :number => 2, :tail => 4}}
  bytes = "\x01\x03ff\x02ww\x04".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal 3, object.child.field_offset(:number)
  assert_equal 6, object.child.field_offset(:tail)
  overridden = Class.new(BinData::Record) do
    uint8 :spacing
    field BinDataLayoutTests::AlignedOctet, :number,
      :spacing => 5, :byte_align => :spacing, :pad_byte => lambda { spacing + 0x80 }
  end
  assert_equal "\x03\x83\x83\x02".b, overridden.new(:spacing => 3, :number => 2).to_binary_s
end

assert('explicit resume and zero-length skip separate successive bit groups') do
  resumed = Class.new(BinData::Record) do
    bit3 :prefix
    resume_byte_alignment
    bit3 :suffix
  end
  skipped = Class.new(BinData::Record) do
    bit3 :prefix
    skip :length => 0
    bit3 :suffix
  end
  values = {:prefix => 5, :suffix => 3}
  [resumed, skipped].each do |klass|
    object = klass.new(values)
    assert_equal "\xa0\x60".b, object.to_binary_s
    assert_equal values, klass.read_exact("\xbf\x7f".b).snapshot
    assert_equal 8, object.field_bit_offset(:suffix)
    assert_equal 2, object.num_bytes
  end
end

assert('byte_align resumes a partial byte even when no whole padding byte is needed') do
  klass = Class.new(BinData::Record) do
    bit3 :prefix
    bit3 :middle, :byte_align => 1
    bit2 :suffix
  end
  object = klass.new(:prefix => 5, :middle => 3, :suffix => 2)
  assert_equal "\xa0\x70".b, object.to_binary_s
  assert_equal object.snapshot, klass.read_exact("\xbf\x77".b).snapshot
  assert_equal 8, object.field_bit_offset(:middle)
  assert_equal 11, object.field_bit_offset(:suffix)
  assert_equal 1, object.field_offset(:suffix)
end

assert('alignment inside a record starting within a byte uses that containing byte as origin') do
  child = Class.new(BinData::Record) do
    bit2 :part
    bit2 :aligned, :byte_align => 2, :pad_byte => 0x5a
  end
  klass = Class.new(BinData::Record) do
    bit3 :prefix
    record :child, :type => child
    bit3 :suffix
  end
  values = {:prefix => 5, :child => {:part => 2, :aligned => 3}, :suffix => 1}
  bytes = "\xb0Z\xc8".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  decoded = klass.read_exact(bytes)
  assert_equal values, decoded.snapshot
  assert_equal 0, decoded.child.abs_offset
  assert_equal 0, decoded.child.rel_offset
  assert_equal 3, decoded.field_bit_offset(:child)
  assert_equal 0, decoded.child.field_bit_offset(:part)
  assert_equal 13, decoded.child.field_bit_offset(:aligned)
  assert_equal 16, decoded.child.field_bit_offset(:aligned, :absolute => true)
  assert_equal 2, decoded.child.field_offset(:aligned)
  assert_equal 18, decoded.field_bit_offset(:suffix)
end

assert('custom primitive positions follow their first byte or bit access') do
  octet = Class.new(BinData::Primitive) do
    uint8 :encoded
    def get; encoded; end
    def set(value); self.encoded = value; end
  end
  packed = Class.new(BinData::Primitive) do
    bit2 :encoded
    def get; encoded; end
    def set(value); self.encoded = value; end
  end
  bytes_record = Class.new(BinData::Record) do
    bit3 :prefix
    field octet, :payload
    uint8 :tail
  end
  object = bytes_record.new(:prefix => 5, :payload => 7, :tail => 9)
  assert_equal "\xa0\x07\x09".b, object.to_binary_s
  assert_equal 1, object.field_offset(:payload)
  assert_equal 8, object.field_bit_offset(:payload)
  decoded = bytes_record.read_exact(object.to_binary_s)
  assert_equal 1, decoded.field_offset(:payload)
  assert_equal 8, decoded.field_bit_offset(:payload)
  bits_record = Class.new(BinData::Record) do
    bit3 :prefix
    field packed, :payload
    bit3 :tail
  end
  object = bits_record.new(:prefix => 5, :payload => 2, :tail => 1)
  assert_equal "\xb1".b, object.to_binary_s
  assert_equal 0, object.field_offset(:payload)
  assert_equal 3, object.field_bit_offset(:payload)
  decoded = bits_record.read_exact("\xb1".b)
  assert_equal object.snapshot, decoded.snapshot
  assert_equal 3, decoded.field_bit_offset(:payload)
end

assert('excluded aligned fields add no padding and have no measured position') do
  klass = Class.new(BinData::Record) do
    uint8 :present
    uint8 :optional, :onlyif => lambda { present == 1 }, :byte_align => 4, :pad_byte => 0xee
    uint8 :tail
  end
  object = klass.new(:present => 0, :optional => 2, :tail => 3)
  assert_equal "\0\x03".b, object.to_binary_s
  assert_equal 1, object.field_offset(:tail)
  assert_raise(BinData::SchemaError) { object.field_offset(:optional) }
  assert_equal({:present => 0, :tail => 3}, klass.read_exact("\0\x03".b).snapshot)
  object.present = 1
  assert_equal "\x01\xee\xee\xee\x02\x03".b, object.to_binary_s
  assert_equal 4, object.field_offset(:optional)
end

assert('skip absolute and relative targets use root and containing-record origins') do
  inner = Class.new(BinData::Record) do
    uint8 :tag
    skip :to_rel_offset => 3, :pad_byte => 0xaa
    uint8 :middle
    skip :to_abs_offset => 7, :pad_byte => 0xbb
    uint8 :tail
  end
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    record :child, :type => inner
  end
  values = {:prefix => 1, :child => {:tag => 2, :middle => 3, :tail => 4}}
  bytes = "\x01\x02\xaa\xaa\x03\xbb\xbb\x04".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal 3, object.child.field_offset(:middle)
  assert_equal 7, object.child.field_offset(:tail, :absolute => true)
end

assert('skip target positions resolve prior measured fields without estimating their sizes') do
  klass = Class.new(BinData::Record) do
    bit3 :bits
    uint8 :tag
    skip :to_rel_offset => lambda { field_offset(:tag) + 3 }, :pad_byte => 0x99
    uint8 :tail
  end
  values = {:bits => 5, :tag => 2, :tail => 3}
  object = klass.new(values)
  assert_equal "\xa0\x02\x99\x99\x03".b, object.to_binary_s
  assert_equal values, klass.read_exact(object.to_binary_s).snapshot
  assert_equal 1, object.field_offset(:tag)
  assert_equal 8, object.field_bit_offset(:tag)
  assert_equal 4, object.field_offset(:tail)
  forward = Class.new(BinData::Record) do
    skip :length => lambda { field_offset(:later) }
    uint8 :later
  end
  assert_raise(BinData::SchemaError) { forward.new.to_binary_s }
  assert_raise(BinData::SchemaError) { forward.read_exact("\x01".b) }
end

assert('cached child positions cannot satisfy future queries in a different traversal') do
  child_type = Class.new(BinData::Record) { uint8 :octet }
  forward = Class.new(BinData::Record) do
    uint8 :prefix
    uint8 :child_position, :value => lambda { child.abs_offset }
    record :child, :type => child_type
  end
  object = forward.new(:prefix => 1, :child => {:octet => 8})
  object.child.to_binary_s
  assert_equal 0, object.child.abs_offset
  assert_raise(BinData::SchemaError) { object.to_binary_s }
  decoded = forward.read_exact("\x01\x02\x08".b)
  assert_equal 2, decoded.child.abs_offset
  assert_raise(BinData::SchemaError) { decoded.to_binary_s }
  previous = Class.new(BinData::Record) do
    uint8 :prefix
    record :child, :type => child_type
    uint8 :child_position, :value => lambda { child.abs_offset }
  end
  valid = previous.new(:prefix => 1, :child => {:octet => 8})
  valid.child.to_binary_s
  assert_equal "\x01\x08\x01".b, valid.to_binary_s
  assert_equal valid.snapshot, previous.read_exact("\x01\x08\x01".b).snapshot
end

assert('standalone size calculations cannot publish positions into an active parent traversal') do
  leaf_type = Class.new(BinData::Record) { uint8 :octet }
  child_type = Class.new(BinData::Record) { record :inner, :type => leaf_type }
  forward = Class.new(BinData::Record) do
    uint8 :child_size, :value => lambda { child.num_bytes }
    uint8 :child_position, :value => lambda { child.inner.abs_offset }
    record :child, :type => child_type
  end
  object = forward.new(:child => {:inner => {:octet => 8}})
  assert_raise(BinData::SchemaError) { object.to_binary_s }
  previous = Class.new(BinData::Record) do
    uint8 :prefix
    record :child, :type => child_type
    uint8 :child_size, :value => lambda { child.num_bytes }
    uint8 :child_position, :value => lambda { child.inner.abs_offset }
  end
  object = previous.new(:prefix => 1, :child => {:inner => {:octet => 8}})
  assert_equal "\x01\x08\x01\x01".b, object.to_binary_s
  assert_equal 1, object.child.abs_offset
  assert_equal 1, object.child.inner.abs_offset
  assert_equal object.snapshot, previous.read_exact("\x01\x08\x01\x01".b).snapshot
end

assert('temporary size measurements can use positions reached within that measurement') do
  leaf_type = Class.new(BinData::Record) { uint8 :octet }
  child_type = Class.new(BinData::Record) do
    record :inner, :type => leaf_type
    uint8 :inner_position, :value => lambda { inner.rel_offset }
  end
  klass = Class.new(BinData::Record) do
    uint8 :child_size, :value => lambda { child.num_bytes }
    record :child, :type => child_type
  end
  object = klass.new(:child => {:inner => {:octet => 8}})
  assert_equal "\x02\x08\0".b, object.to_binary_s
  assert_equal 1, object.child.inner.abs_offset
  decoded = klass.read_exact("\x02\x08\0".b)
  assert_equal 8, decoded.child.inner.octet
  assert_equal 1, decoded.child.inner.abs_offset
end

assert('standalone layout values share an existing reader and distinguish local absolute positions') do
  reader = BinData::Reader.new('ab....Z', BinData::Context.new({}))
  reader.read(2)
  skip = BinData::Skip.new(:to_rel_offset => 3)
  assert_true skip.read(reader).equal?(skip)
  assert_equal ''.b, skip.snapshot
  assert_equal 5, reader.offset
  BinData::Skip.read(reader, :to_abs_offset => 6)
  assert_equal 'Z'.b, reader.read(1)
  assert_equal ''.b, BinData::Align.new(:boundary => 4).to_binary_s
  assert_equal nil, BinData::ResumeByteAlignment.new.snapshot
  bit_reader = BinData::Reader.new("\xbf\x60".b, BinData::Context.new({}))
  assert_equal 5, BinData::Bit3.read(bit_reader).snapshot
  BinData::ResumeByteAlignment.read(bit_reader)
  assert_equal 8, bit_reader.bit_position
  assert_equal 3, BinData::Bit3.read(bit_reader).snapshot
end

assert('large verified padding is processed in bounded chunks') do
  source = BinDataLayoutTests::ForwardStream.new("\xc3".b * 9001)
  context = BinData::Context.new(:max_bytes => 9001)
  reader = BinData::Reader.new(source, context, :length => 9001)
  BinData::Skip.read(reader, :length => 9001, :pad_byte => 0xc3, :verify_padding => true)
  assert_equal [4096, 4096, 809], source.calls
  assert_equal 9001, context.bytes
  assert_equal 9001, reader.offset
  assert_equal "\xc3".b * 9001, BinData::Skip.new(:length => 9001, :pad_byte => 0xc3).to_binary_s(:max_bytes => 9001)
end

assert('padding reuses a charged EOF lookahead without charging the byte twice') do
  source = BinDataLayoutTests::ForwardStream.new('abc')
  context = BinData::Context.new(:max_bytes => 3)
  reader = BinData::Reader.new(source, context)
  assert_false reader.at_end?
  assert_equal 1, context.bytes
  BinData::Skip.read(reader, :length => 3)
  assert_equal 3, reader.offset
  assert_equal 3, context.bytes
  assert_equal [1, 2], source.calls
end

assert('padding preflights the entire budget and boundary before changing bit alignment') do
  context = BinData::Context.new(:max_bytes => 2)
  reader = BinData::Reader.new("\xa0ZZZ".b, context)
  BinData::Bit3.read(reader)
  assert_raise(BinData::LimitError) { BinData::Skip.read(reader, :length => 2) }
  assert_equal 3, reader.bit_position
  assert_equal 1, reader.offset
  assert_equal 1, context.bytes
  bounded = BinData::Reader.new("\xa0Z".b, BinData::Context.new({}))
  BinData::Bit3.read(bounded)
  assert_raise(BinData::TruncatedError) { BinData::Skip.read(bounded, :length => 2) }
  assert_equal 3, bounded.bit_position
  assert_equal 1, bounded.offset
  source = BinDataLayoutTests::ForwardStream.new('abc')
  unbounded = BinData::Reader.new(source, BinData::Context.new(:max_bytes => 2))
  assert_raise(BinData::LimitError) { BinData::Skip.read(unbounded, :length => 3) }
  assert_equal [], source.calls
end

assert('padding is confined to buffer regions and verified failure preserves the record value') do
  inner = Class.new(BinData::Record) do
    uint8 :tag
    skip :length => 2, :verify_padding => true
    uint8 :tail
  end
  klass = Class.new(BinData::Record) do
    buffer :entry, :length => 3, :type => inner
    uint8 :tail
  end
  object = klass.new(:entry => {:tag => 1, :tail => 2}, :tail => 3)
  assert_raise(BinData::EncodeError) { object.to_binary_s }
  assert_raise(BinData::TruncatedError) { klass.read_exact("\x01\0\0\x03".b) }
  record = inner.new(:tag => 9, :tail => 8)
  original = record.snapshot
  assert_raise(BinData::DecodeError) { record.read_exact("\x01\0x\x02".b) }
  assert_equal original, record.snapshot
end

assert('backward skip targets and invalid dynamic padding values fail before padding I/O') do
  reader = BinData::Reader.new('abc', BinData::Context.new({}))
  reader.read(2)
  assert_raise(BinData::DecodeError) { BinData::Skip.read(reader, :to_abs_offset => 1) }
  assert_equal 2, reader.offset
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    skip :to_abs_offset => 0
  end
  assert_raise(BinData::EncodeError) { klass.new(:prefix => 1).to_binary_s }
  [-1, 1.5, '2', nil].each do |invalid|
    padding = BinData::Skip.new(:length => lambda { invalid })
    assert_raise(BinData::EncodeError) { padding.to_binary_s }
    assert_raise(BinData::DecodeError) { padding.read('abc') }
  end
  [-1, 256, 1.5, 'x'].each do |invalid|
    padding = BinData::Skip.new(:length => 1, :pad_byte => lambda { invalid })
    assert_raise(BinData::EncodeError) { padding.to_binary_s }
    assert_raise(BinData::DecodeError) { padding.read('a') }
  end
end

assert('layout declarations reject unsupported conflicting and invalid static options') do
  invalid_skips = [
    {}, {:length => -1}, {:length => 1.5}, {:length => 1, :to_abs_offset => 3},
    {:to_abs_offset => 3, :to_rel_offset => 4}, {:length => 1, :until_valid => :uint8},
    {:length => 1, :pad_byte => 256}, {:length => 1, :verify_padding => :flag},
    {:length => 1, :initial_value => ''}, {:length => 1, :value => ''},
    {:length => 1, :unknown => true}
  ]
  invalid_skips.each do |options|
    assert_raise(BinData::SchemaError) { BinData::Skip.new(options) }
  end
  [{}, {:boundary => 0}, {:boundary => -1}, {:boundary => 2, :length => 1}].each do |options|
    assert_raise(BinData::SchemaError) { BinData::Align.new(options) }
  end
  assert_raise(BinData::SchemaError) { BinData::ResumeByteAlignment.new(:length => 0) }
  assert_raise(BinData::SchemaError) { BinData::Uint8.new(:byte_align => 0) }
  assert_raise(BinData::SchemaError) { BinData::Uint8.new(:pad_byte => 0) }
  assert_raise(BinData::SchemaError) { BinData::Uint8.new(:verify_padding => true) }
  assert_raise(BinData::SchemaError) { BinData::Skip.new(:length => :unknown) }
  forward = Class.new(BinData::Record) do
    skip :length => :later
    uint8 :later
  end
  assert_raise(BinData::SchemaError) { forward.new }
  forward_alignment = Class.new(BinData::Record) do
    uint8 :early, :byte_align => :later
    uint8 :later
  end
  assert_raise(BinData::SchemaError) { forward_alignment.new }
end

assert('layout measurement refreshes positions after in-place compound mutation') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint8
    uint8 :tail, :byte_align => 4
  end
  object = klass.new(:items => [1], :tail => 9)
  assert_equal 4, object.field_offset(:tail)
  object.items.concat([2, 3, 4, 5])
  object.measure_layout!
  assert_equal 8, object.field_offset(:tail)
  assert_equal "\x01\x02\x03\x04\x05\0\0\0\x09".b, object.to_binary_s
end
