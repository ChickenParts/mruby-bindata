module ScanExamples
  class SeekableInput
    attr_reader :pos, :read_calls, :seek_calls
    def initialize(bytes, position = 0)
      @bytes, @pos = bytes.b, position
      @read_calls, @seek_calls = 0, 0
    end
    def size; @bytes.bytesize; end
    def read(count)
      @read_calls += 1
      return nil if @pos >= @bytes.bytesize
      count = 2 if count > 2
      result = @bytes.byteslice(@pos, count)
      @pos += result.bytesize
      result
    end
    def seek(position, origin)
      raise ArgumentError, 'absolute seek required' unless origin == 0
      @seek_calls += 1
      @pos = position
      0
    end
  end

  class ForwardInput
    attr_reader :read_calls
    def initialize(bytes); @bytes, @position, @read_calls = bytes.b, 0, 0; end
    def read(count)
      @read_calls += 1
      result = @bytes.byteslice(@position, count)
      @position += result.bytesize if result
      result
    end
  end

  class PatternRecord < BinData::Record
    skip :padding, :pattern => 'MG'.b
    string :magic, :length => 2, :assert => 'MG'.b
    uint8 :version
  end

  class HeaderScan < BinData::Skip
    mandatory_parameter :expected
    endian :big
    uint16 :identifier, :assert => lambda { |value| value == expected }
  end

  class ExtendedHeaderScan < HeaderScan
    uint8 :version, :assert => 1
  end

  class ProbeFailure < StandardError; end
  class BrokenProbe < BinData::BasePrimitive
    def sensible_default; 0; end
    def read_and_return_value(io); raise ProbeFailure, 'probe callback failed'; end
    def value_to_binary_string(value); "\0".b; end
  end
end

assert('literal skip scans leave the marker unconsumed and preserve only the padding length') do
  object = ScanExamples::PatternRecord.read_exact("junkMG\x07".b)
  assert_equal({:padding => ''.b, :magic => 'MG'.b, :version => 7}, object.snapshot)
  assert_equal ''.b, object.padding
  assert_equal "\0\0\0\0MG\x07".b, object.to_binary_s
  assert_equal 7, object.num_bytes
  assert_equal 4, object.field_offset(:magic)
  copy = object.copy_with_context(BinData::Context.new({}))
  assert_equal object.to_binary_s, copy.to_binary_s
  copy.padding = ''.b
  assert_equal "MG\x07".b, copy.to_binary_s
  assert_equal "\0\0\0\0MG\x07".b, object.to_binary_s
end

assert('literal scans support overlapping binary patterns without mutating schema input') do
  pattern = "A\0A\xff".b
  options = {:pattern => pattern}
  padding = BinData::Skip.new(options)
  pattern.replace('changed')
  reader = BinData::Reader.new("A\0A\0A\xff!".b, BinData::Context.new({}))
  padding.read(reader)
  assert_equal 2, reader.offset
  assert_equal "A\0A\xff".b, reader.read(4)
  assert_equal "\0\0".b, padding.to_binary_s
  assert_equal ''.b, padding.snapshot
  assert_equal 2, padding.num_bytes
  assert_equal ''.b, padding.new.to_binary_s
  padding.clear
  assert_equal ''.b, padding.to_binary_s
end

assert('until_valid descriptors and inline blocks validate every candidate before accepting it') do
  klass = Class.new(BinData::Record) do
    skip :padding do
      string :magic, :length => 2, :assert => 'MG'.b
      uint8 :version, :assert => 1
    end
    string :magic, :length => 2
    uint8 :version
  end
  object = klass.read_exact("xxMG\0MG\x01".b)
  assert_equal({:padding => ''.b, :magic => 'MG'.b, :version => 1}, object.snapshot)
  assert_equal "\0\0\0\0\0MG\x01".b, object.to_binary_s
  reader = BinData::Reader.new("xxAB!".b, BinData::Context.new({}))
  padding = BinData::Skip.read(reader, :until_valid => [:string, {:length => 2, :assert => 'AB'.b}])
  assert_equal 2, reader.offset
  assert_equal 'AB!'.b, reader.read(3)
  assert_equal "\0\0".b, padding.to_binary_s
end

assert('standalone skip subclasses inherit validator schemas endian and custom parameters') do
  reader = BinData::Reader.new("\0\x12\x34\0\x12\x34\x01!".b, BinData::Context.new({}))
  padding = ScanExamples::ExtendedHeaderScan.read(reader, :expected => 0x1234)
  assert_equal 4, reader.offset
  assert_equal "\x12\x34\x01".b, reader.read(3)
  assert_equal "\0\0\0\0".b, padding.to_binary_s
  assert_equal ''.b, padding.snapshot
  assert_raise(BinData::SchemaError) { ScanExamples::HeaderScan.uint8(:late) }
  simple = BinData::Reader.new("x\x12\x34".b, BinData::Context.new({}))
  ScanExamples::HeaderScan.read(simple, :expected => 0x1234)
  assert_equal 1, simple.offset
end

assert('scan validator expressions retain the containing record and element context') do
  klass = Class.new(BinData::Record) do
    uint8 :expected
    skip do
      uint8 :candidate, :assert => lambda { |value| value == parent.expected }
    end
    uint8 :number
  end
  object = klass.read_exact("\xaa\x01\x02\xaa".b)
  assert_equal 0xaa, object.number
  assert_equal "\xaa\0\0\xaa".b, object.to_binary_s
  array_schema = Class.new(BinData::Record) do
    array :entries, :initial_length => 2 do
      struct do
        skip :padding, :pattern => 'A'.b
        string :marker, :length => 1
      end
    end
  end
  entries = array_schema.read_exact('xAyzA'.b)
  assert_equal [{:padding => ''.b, :marker => 'A'.b}, {:padding => ''.b, :marker => 'A'.b}], entries.entries.map { |item| item.snapshot }
  assert_equal "\0A\0\0A".b, entries.to_binary_s
end

assert('scanning assertions remain immediate when the surrounding operation has deferred jobs') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    delayed_io :saved, :read_abs_offset => 6, :type => [:uint8, {:assert => 9}]
    skip do
      string :magic, :length => 2, :assert => 'MG'.b
      uint8 :version, :assert => 1
    end
    string :magic, :length => 2
    uint8 :version
  end
  object = klass.read_exact("MG\0MG\x01\x09".b)
  assert_equal 'MG'.b, object.magic
  assert_equal 1, object.version
  assert_equal 9, object.saved.snapshot
  assert_equal "\0\0\0MG\x01\x09".b, object.to_binary_s
  assert_equal 3, object.field_offset(:magic)
end

assert('scan probes complete their own delayed validation without publishing probe state') do
  validator = Class.new(BinData::Record) do
    uint8 :location
    delayed_io :marker, :read_abs_offset => lambda { abs_offset + location },
      :type => [:uint8, {:assert => 0xaa}]
  end
  klass = Class.new(BinData::Record) do
    skip :padding, :until_valid => validator
    uint8 :location
    uint8 :marker
  end
  object = klass.read_exact("\xff\0\x01\xaa".b)
  assert_equal({:padding => ''.b, :location => 1, :marker => 0xaa}, object.snapshot)
  assert_equal "\0\0\x01\xaa".b, object.to_binary_s
end

assert('scan cursors preserve nonzero stream origins and enforce region boundaries') do
  source = ScanExamples::SeekableInput.new("PREjunkMG\x07!".b, 3)
  object = ScanExamples::PatternRecord.read(source)
  assert_equal 7, object.version
  assert_equal 10, source.pos
  assert_equal '!'.b, source.read(1)
  assert_true source.seek_calls > 0
  reader = BinData::Reader.new('xxAB'.b, BinData::Context.new({}))
  child = reader.subreader(3)
  assert_raise(BinData::TruncatedError) { BinData::Skip.read(child, :pattern => 'AB'.b) }
  assert_equal 0, child.offset
  child.close
  assert_equal 'xxAB'.b, reader.read(4)
end

assert('scan budgets count every candidate retry byte and reserved restoration seek') do
  context = BinData::Context.new(:max_scan_bytes => 6, :max_seeks => 11, :max_bytes => 35)
  reader = BinData::Reader.new('ABABXABABY'.b, context)
  padding = BinData::Skip.read(reader, :pattern => 'ABABY'.b)
  assert_equal 5, reader.offset
  assert_equal 35, context.bytes
  assert_equal 11, context.seeks
  assert_equal "\0\0\0\0\0".b, padding.to_binary_s
  [{:max_scan_bytes => 5}, {:max_seeks => 10}, {:max_bytes => 34}].each do |limit|
    context = BinData::Context.new(limit)
    reader = BinData::Reader.new('ABABXABABY'.b, context)
    assert_raise(BinData::LimitError) { BinData::Skip.read(reader, :pattern => 'ABABY'.b) }
    assert_equal 0, reader.offset
  end
end

assert('scan limits remain cumulative across multiple fields and preserve previous values on failure') do
  klass = Class.new(BinData::Record) do
    skip :pattern => 'A'.b
    string :alpha, :length => 1
    skip :pattern => 'B'.b
    string :beta, :length => 1
  end
  object = klass.read_exact('xAyB'.b, :max_scan_bytes => 4, :max_bytes => 8, :max_seeks => 6)
  assert_equal "\0A\0B".b, object.to_binary_s
  before = object.snapshot
  [:max_scan_bytes, :max_bytes, :max_seeks].each do |name|
    limit = name == :max_scan_bytes ? 3 : (name == :max_bytes ? 7 : 5)
    assert_raise(BinData::LimitError) { object.read_exact('xAyB'.b, name => limit) }
    assert_equal before, object.snapshot
    assert_equal "\0A\0B".b, object.to_binary_s
  end
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_bytes => 3) }
end

assert('scanning distinguishes no matching candidate from an incomplete trailing candidate') do
  [['zzXY'.b, BinData::DecodeError], ['zzAB'.b, BinData::TruncatedError], [''.b, BinData::DecodeError]].each do |entry|
    reader = BinData::Reader.new(entry[0], BinData::Context.new({}))
    error_class = nil
    begin
      BinData::Skip.read(reader, :pattern => 'ABCD'.b)
    rescue BinData::DecodeError => error
      error_class = error.class
    end
    assert_equal entry[1], error_class
    assert_equal 0, reader.offset
  end
  reader = BinData::Reader.new("\x02\x03".b, BinData::Context.new({}))
  assert_raise(BinData::DecodeError) { BinData::Skip.read(reader, :until_valid => [:uint8, {:assert => 1}]) }
  reader = BinData::Reader.new('xAB'.b, BinData::Context.new({}))
  assert_raise(BinData::TruncatedError) { BinData::Skip.read(reader, :until_valid => [:string, {:length => 4, :assert => 'ABCD'.b}]) }
end

assert('scan capability and callback failures propagate without consuming sequential input') do
  source = ScanExamples::ForwardInput.new('xAB'.b)
  reader = BinData::Reader.new(source, BinData::Context.new({}), :length => 3)
  assert_raise(BinData::CapabilityError) { BinData::Skip.read(reader, :pattern => 'AB'.b) }
  assert_equal 0, source.read_calls
  assert_equal 0, reader.offset
  reader = BinData::Reader.new('xAB'.b, BinData::Context.new({}))
  assert_raise(ScanExamples::ProbeFailure) { BinData::Skip.read(reader, :until_valid => ScanExamples::BrokenProbe) }
  assert_equal 0, reader.offset
  padding = BinData::Skip.new(:pattern => 'AB'.b)
  padding.read('xxxAB'.b)
  assert_raise(BinData::DecodeError) { padding.read('xyz'.b) }
  assert_equal "\0\0\0".b, padding.to_binary_s
end

assert('scan padding output and optional padding verification use the retained length') do
  reader = BinData::Reader.new("\xff\xffAB".b, BinData::Context.new({}))
  padding = BinData::Skip.read(reader, :pattern => 'AB'.b, :pad_byte => 0xff, :verify_padding => true)
  assert_equal "\xff\xff".b, padding.to_binary_s
  assert_equal 2, reader.offset
  assert_raise(BinData::DecodeError) do
    BinData::Skip.read('xAB'.b, :pattern => 'AB'.b, :pad_byte => 0, :verify_padding => true)
  end
end

assert('scan declarations reject conflicting targets invalid patterns and excessive nesting') do
  invalid = [{:pattern => ''}, {:pattern => :marker}, {:pattern => 1},
    {:pattern => lambda { 'AB' }}, {:until_valid => nil}, {:until_valid => 1},
    {:pattern => 'AB', :until_valid => :uint8}, {:pattern => 'AB', :length => 2},
    {:until_valid => :uint8, :to_rel_offset => 1}]
  invalid.each { |options| assert_raise(BinData::SchemaError) { BinData::Skip.new(options) } }
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { skip(:until_valid => :uint8) { uint8 :candidate } }
  end
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      skip :until_valid => [:string, {:length => :later}]
      uint8 :later
    end.new
  end
  nested = :uint8
  70.times { nested = [:skip, {:until_valid => nested}] }
  assert_raise(BinData::SchemaError) { BinData.type(nested) }
end
