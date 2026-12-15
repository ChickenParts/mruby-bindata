module WrapperExamples
  class Header < BinData::Buffer
    default_parameter :length => 3
    uint8 :kind
    uint16le :identifier
  end

  class ByteBlock < BinData::Buffer
    mandatory_parameter :width
    default_parameter :length => :width
    string :length => :width
  end

  class ReadOnlySource
    attr_reader :calls
    def initialize(bytes); @bytes, @offset, @calls = bytes, 0, 0; end
    def read(count)
      @calls += 1
      bytes = @bytes.byteslice(@offset, count)
      @offset += bytes.bytesize if bytes
      bytes
    end
  end
end

assert('standalone Buffer wraps scalar compound and prototype types') do
  scalar = BinData::Buffer.new(4660, :type => :uint16le, :length => 2)
  assert_equal "\x34\x12".b, scalar.to_binary_s
  assert_equal 4660, BinData::Buffer.read_exact("\x34\x12", :type => :uint16le, :length => 2).value
  assert_equal 2, scalar.num_bytes
  assert_equal 2, scalar.raw_num_bytes
  prototype = BinData::Uint16le.new(:initial_value => 7)
  object = BinData::Buffer.new(:type => prototype, :length => 2)
  assert_equal 7, object.value
  assert_equal "\x07\0".b, object.to_binary_s
  structure = WrapperExamples::Header.new({:kind => 3, :identifier => 4660}, {})
  assert_equal 3, structure.kind
  assert_equal 4660, structure[:identifier]
  assert_equal "\x03\x34\x12".b, structure.to_binary_s
  structure.identifier = 513
  structure[:kind] = 4
  assert_equal({:kind => 4, :identifier => 513}, structure.snapshot)
  assert_equal "\x04\x01\x02".b, structure.to_binary_s
end

assert('Buffer raw size measures its child independently of the fixed region') do
  object = BinData::Buffer.new('abc', :type => :rest, :length => 2)
  assert_equal 3, object.raw_num_bytes
  assert_equal 2, object.num_bytes
  assert_raise(BinData::EncodeError) { object.to_binary_s }
  assert_raise(BinData::LimitError) { object.raw_num_bytes(:max_bytes => 2) }
  assert_raise(BinData::LimitError) { object.num_bytes(:max_bytes => 1) }
  padded = BinData::Buffer.new(9, :type => :uint8, :length => 3, :exact => false)
  assert_equal 1, padded.raw_num_bytes
  assert_equal 3, padded.num_bytes
  assert_equal "\x09\0\0".b, padded.to_binary_s
  assert_equal 8, BinData::Buffer.read_exact("\x08ab", :type => :uint8, :length => 3, :exact => false).value
  assert_raise(BinData::DecodeError) { BinData::Buffer.read("\x08ab", :type => :uint8, :length => 3) }
end

assert('standalone wrapper defaults lifecycle and prototype copies are independent') do
  prototype = WrapperExamples::Header.new({:kind => 1, :identifier => 513}, {})
  copy = prototype.new
  assert_equal({:kind => 0, :identifier => 0}, copy.snapshot)
  assert_true copy.clear?
  copy.kind = 3
  assert_false copy.clear?
  assert_equal 1, prototype.kind
  copy.clear
  assert_true copy.clear?
  assert_equal({:kind => 0, :identifier => 0}, copy.snapshot)
  array = BinData::Array.new(:type => prototype, :initial_length => 2)
  assert_equal [{:kind => 0, :identifier => 0}, {:kind => 0, :identifier => 0}], array.snapshot
  array[0].kind = 8
  assert_equal 0, array[1].kind
end

assert('wrapper class declarations preserve parameters inherited fields and parent contexts') do
  object = WrapperExamples::ByteBlock.new('xy', :width => 2)
  assert_equal 'xy'.b, object.to_binary_s
  assert_equal 2, object.num_bytes
  assert_equal 2, object.raw_num_bytes
  record = Class.new(BinData::Record) do
    uint8 :width
    field WrapperExamples::ByteBlock, :body, :width => :width
  end
  assert_equal "\x02xy".b, record.new(:width => 2, :body => 'xy').to_binary_s
  assert_equal 'xy'.b, record.read_exact("\x02xy").body
  base = Class.new(BinData::Buffer) do
    uint8 :first
  end
  derived = Class.new(base) do
    default_parameter :length => 2
    uint8 :second
  end
  assert_equal "\x01\x02".b, derived.new({:first => 1, :second => 2}, {}).to_binary_s
  assert_raise(BinData::SchemaError) { derived.uint8 :later }
  assert_raise(BinData::SchemaError) { WrapperExamples::Header.new(:type => :uint8) }
end

assert('Rest exposes bytes as a standalone value and remains bounded by its input region') do
  rest = BinData::Rest.read_exact("\0\xffabc".b)
  assert_equal "\0\xffabc".b, rest.value
  assert_equal 5, rest.bytesize
  assert_equal 255, rest.getbyte(1)
  assert_equal "\0\xffabc".b, rest.to_binary_s
  assert_equal 5, rest.num_bytes
  rest.clear
  assert_true rest.clear?
  assert_equal ''.b, rest.value
  prototype = BinData::Rest.new('old')
  assert_equal ''.b, prototype.new.value
  descriptor = BinData::Buffer.new(:type => prototype, :length => 2)
  assert_equal 'ab'.b, descriptor.read_exact('ab').value
  assert_raise(BinData::LimitError) { BinData::Rest.read('abc', {}, :max_bytes => 2) }
  assert_raise(BinData::LimitError) { BinData::Rest.new('abc').to_binary_s(:max_bytes => 2) }
end

assert('CountBytesRemaining reads the current bound and occupies no wire bytes') do
  object = BinData::CountBytesRemaining.read('abcd')
  assert_equal 4, object.value
  assert_equal 4, object.to_i
  assert_equal ''.b, object.to_binary_s
  assert_equal 0, object.num_bytes
  object.clear
  assert_true object.clear?
  assert_equal 0, object.value
  object.assign(8)
  assert_equal 8, object.value
  assert_raise(TypeError) { object.assign(-1) }
  reader = BinData::Reader.new('abcd', BinData::Context.new({}))
  reader.read(1)
  assert_equal 3, BinData::CountBytesRemaining.new.read(reader).value
  assert_equal 1, reader.offset
  reader.with_region(2, :exact => false) do |region|
    assert_equal 2, BinData::CountBytesRemaining.new.read(region).value
  end
  assert_equal 3, reader.offset
  assert_raise(BinData::DecodeError) { BinData::CountBytesRemaining.read_exact('a') }
  assert_equal 0, BinData::CountBytesRemaining.read_exact('').value
end

assert('Rest and CountBytesRemaining report unknown length without consuming an unbounded stream') do
  source = WrapperExamples::ReadOnlySource.new('abc')
  assert_raise(BinData::CapabilityError) { BinData::Rest.read(source) }
  assert_equal 0, source.calls
  assert_raise(BinData::CapabilityError) { BinData::CountBytesRemaining.read(source) }
  assert_equal 0, source.calls
  reader = BinData::Reader.new(source, BinData::Context.new({}), :length => 3)
  assert_equal 3, BinData::CountBytesRemaining.new.read(reader).value
  assert_equal 'abc'.b, BinData::Rest.new.read(reader).value
end
