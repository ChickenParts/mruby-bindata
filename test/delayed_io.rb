module BinDataDelayedTests
  class Source
    attr_reader :bytes, :pos
    def initialize(bytes, prefix = 0)
      @bytes, @pos = bytes.dup, prefix
    end
    def size; @bytes.bytesize; end
    def read(count)
      return nil if @pos >= @bytes.bytesize
      count = 2 if count > 2
      result = @bytes.byteslice(@pos, count)
      @pos += result.bytesize
      result
    end
    def seek(position, origin)
      raise ArgumentError, 'expected absolute seek' unless origin == 0
      @pos = position
      0
    end
  end

  class Forward
    def initialize(bytes); @bytes, @pos = bytes, 0; end
    def read(count)
      result = @bytes.byteslice(@pos, count)
      @pos += result.bytesize if result
      result
    end
  end

  class Explicit < BinData::Record
    uint8 :data_offset
    uint8 :data_length
    delayed_io :payload, :read_abs_offset => :data_offset,
               :type => [:string, { :length => :data_length }]
  end

  class Automatic < Explicit
    auto_call_delayed_io
  end

  class DirectoryEntry < BinData::Record
    endian :little
    uint16 :data_offset
    uint16 :data_length
    delayed_io :payload, :read_abs_offset => :data_offset do
      string :data, :length => :data_length
    end
  end

  class IndexedFile < BinData::Record
    auto_call_delayed_io
    string :magic, :length => 4, :assert => 'IDX1'.b
    uint8 :version, :assert => 1
    uint8 :entry_count
    array :entries, :type => DirectoryEntry, :initial_length => :entry_count
  end
end

assert('automatic delayed fields resolve forward headers and independent wire bytes') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    delayed_io :payload, :read_abs_offset => :data_offset,
               :type => [:string, { :length => :data_length }]
    uint8 :data_offset
    uint8 :data_length
  end
  wire = "\x04\x02\0\0ab".b
  record = klass.read_exact(wire)
  assert_equal 'ab'.b, record.payload.snapshot
  assert_equal wire, record.to_binary_s
  assert_equal 6, record.num_bytes
  assert_equal 4, record.field_offset(:payload)
  assert_equal 2, record.payload.num_bytes
end

assert('indexed file directories decode noncontiguous payloads and preserve absolute positions') do
  wire = "IDX1\x01\x02\x10\0\x03\0\x14\0\x02\0\0\0abc\0de".b
  record = BinDataDelayedTests::IndexedFile.read_exact(wire)
  assert_equal ['abc'.b, 'de'.b], record.entries.map { |entry| entry.payload.snapshot }
  assert_equal [16, 20], record.entries.map { |entry| entry.payload.abs_offset }
  assert_equal [10, 10], record.entries.map { |entry| entry.field_offset(:payload) }
  assert_equal wire, record.to_binary_s
  assert_equal 22, record.num_bytes
end

assert('explicit delayed reads retain the caller cursor and become measurable after the pass') do
  reader = BinData::Reader.new("\x04\x02\0\0abZ".b, BinData::Context.new({}))
  record = BinDataDelayedTests::Explicit.read(reader)
  assert_equal ''.b, record.payload.snapshot
  assert_equal 2, reader.offset
  assert_raise(BinData::SchemaError) { record.field_offset(:payload) }
  assert_equal record.payload, record.payload.read_now!
  assert_equal 'ab'.b, record.payload.snapshot
  assert_equal 2, reader.offset
  assert_equal 4, record.field_offset(:payload)
  assert_equal "\0\0".b, reader.read(2)
end

assert('read callbacks see the staged receiver and complete explicit passes before exactness') do
  record = BinDataDelayedTests::Explicit.new(:data_offset => 0, :data_length => 0)
  seen = nil
  result = record.read_exact("\x04\x02\0\0ab".b) do |staged|
    seen = staged
    record.payload.read_now!
  end
  assert_true seen.equal?(record)
  assert_true result.equal?(record)
  assert_equal 'ab'.b, record.payload.snapshot
  assert_equal "\x04\x02\0\0ab".b, record.to_binary_s { |value| value.payload.write_now! }
end

assert('automatic delayed reads advance to the furthest payload for concatenated records') do
  reader = BinData::Reader.new("\x04\x02\0\0abZ".b, BinData::Context.new({}))
  record = BinDataDelayedTests::Automatic.read(reader)
  assert_equal 'ab'.b, record.payload.snapshot
  assert_equal 6, reader.offset
  assert_equal 'Z'.b, reader.read(1)
end

assert('delayed offsets use the root stream origin even at a nonzero physical position') do
  source = BinDataDelayedTests::Source.new("PRE\x04\x03\0\0abc!".b, 3)
  record = BinDataDelayedTests::Automatic.read(source)
  assert_equal 'abc'.b, record.payload.snapshot
  assert_equal 10, source.pos
  assert_equal '!'.b, source.read(1)
end

assert('automatic delayed reads are transactional on payload and trailing-byte failures') do
  klass = Class.new(BinDataDelayedTests::Automatic) do
    uint8 :check, :value => lambda { payload.to_s.getbyte(0) }
  end
  record = klass.read_exact("\x04\x02a\0ab".b)
  before = record.snapshot
  assert_raise(BinData::DecodeError) { record.read_exact("\x04\x02a\0xb".b) }
  assert_equal before, record.snapshot
  assert_equal 4, record.field_offset(:payload)
  assert_raise(BinData::DecodeError) { record.read_exact("\x04\x02a\0ab!".b) }
  assert_equal before, record.snapshot
end

assert('failed explicit delayed reads preserve the previous typed value') do
  klass = Class.new(BinData::Record) do
    delayed_io :payload, :read_abs_offset => 1, :type => [:uint8, { :assert => 7 }]
  end
  source = BinDataDelayedTests::Source.new("\0\x07\x09".b)
  record = klass.read(source)
  record.payload.read_now!
  assert_equal 7, record.payload.snapshot
  record.payload.abs_offset = 2
  assert_raise(BinData::DecodeError) { record.payload.read_now! }
  assert_equal 7, record.payload.snapshot
  assert_equal 1, record.field_offset(:payload)
  assert_equal 0, source.pos
end

assert('a failed restoration preserves a retained automatic value and invalidates its cursor') do
  source_class = Class.new(BinDataDelayedTests::Source) do
    attr_accessor :fail_at
    def seek(position, origin)
      raise RuntimeError, 'source restoration failed' if position == @fail_at
      super
    end
  end
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :marker
    delayed_io :payload, :read_abs_offset => 2, :type => :uint8
  end
  source = source_class.new("\x01\x09\x07".b)
  record = klass.read(source)
  assert_equal 7, record.payload.snapshot
  assert_equal 3, source.pos
  record.payload.abs_offset = 1
  source.fail_at = 3
  assert_raise(BinData::CapabilityError) { record.payload.read_now! }
  assert_equal 7, record.payload.snapshot
  assert_equal 2, record.field_offset(:payload)
  assert_raise(BinData::CursorError) { record.payload.read_now! }
  assert_equal 7, record.payload.snapshot
end

assert('automatic delayed dependencies resolve values before dependent offsets') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    delayed_io :payload, :read_abs_offset => lambda { location.to_i }, :type => :uint8
    delayed_io :location, :read_abs_offset => 0, :type => :uint8
  end
  record = klass.read_exact("\x02\0\x7f".b)
  assert_equal 2, record.location.snapshot
  assert_equal 127, record.payload.snapshot
end

assert('backward delayed payloads use the received computed length until validation') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    delayed_io :payload, :read_abs_offset => 0 do
      string :text, :length => :data_length
    end
    skip :length => 3
    uint8 :data_length, :value => lambda { payload.length }
  end
  record = klass.read_exact("abc\x03".b)
  assert_equal 'abc'.b, record.payload.snapshot
  assert_equal 3, record.data_length
  assert_equal "abc\x03".b, record.to_binary_s
end

assert('cyclic delayed dependencies fail deterministically') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    delayed_io :left, :read_abs_offset => lambda { right.to_i }, :type => :uint8
    delayed_io :right, :read_abs_offset => lambda { left.to_i }, :type => :uint8
  end
  assert_raise(BinData::SchemaError) { klass.read("\0\0".b) }
end

assert('backward and overlapping delayed writes are ordered and charge each overwrite') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint16be :header
    delayed_io :earlier, :read_abs_offset => 1, :type => :uint16be
    delayed_io :later, :read_abs_offset => 2, :type => :uint8
  end
  record = klass.new(:header => 0x1234, :earlier => 0x5678, :later => 0x9a)
  assert_equal "\x12\x56\x9a".b, record.to_binary_s(:max_bytes => 5)
  assert_raise(BinData::LimitError) { record.to_binary_s(:max_bytes => 4) }
  assert_equal [1, 2], [record.field_offset(:earlier), record.field_offset(:later)]
end

assert('explicit delayed write offsets override reads without changing the declared schema') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :header
    delayed_io :payload, :read_abs_offset => 1, :write_abs_offset => 3, :type => :uint8
  end
  record = klass.read_exact("\x01\x07".b)
  assert_equal "\x01\0\0\x07".b, record.to_binary_s
  record.payload.abs_offset = 2
  assert_equal "\x01\0\x07".b, record.to_binary_s
end

assert('failed delayed output preserves both record and proxy positions from the prior traversal') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :data_offset
    delayed_io :payload, :read_abs_offset => :data_offset, :type => :uint8
    delayed_io :trailer, :read_abs_offset => 5, :type => :uint8
  end
  record = klass.new(:data_offset => 4, :payload => 7, :trailer => 9)
  assert_equal "\x04\0\0\0\x07\x09".b, record.to_binary_s
  record.data_offset = 3
  assert_raise(BinData::LimitError) { record.to_binary_s(:max_bytes => 5) }
  assert_equal 4, record.field_offset(:payload)
  assert_equal 4, record.payload.abs_offset
end

assert('nested buffers constrain delayed input and output capabilities') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :prefix
    buffer :body, :length => 4 do
      uint8 :data_offset
      delayed_io :payload, :read_abs_offset => :data_offset, :type => :uint8
    end
    uint8 :tail
  end
  wire = "\x11\x04\0\0\x55\x66".b
  record = klass.read_exact(wire)
  assert_equal 0x55, record.body.payload.snapshot
  assert_equal wire, record.to_binary_s
  assert_raise(BinData::DecodeError) { klass.read_exact("\x11\x05\0\0\x55\x66".b) }
  assert_raise(BinData::DecodeError) { klass.read_exact("\x11\x00\0\0\x55\x66".b) }
  record.body.data_offset = 5
  assert_raise(BinData::EncodeError) { record.to_binary_s }
end

assert('delayed passes reject nonseekable inputs and outputs and unknown input bounds') do
  source = BinDataDelayedTests::Forward.new("\x04\x02\0\0ab".b)
  reader = BinData::Reader.new(source, BinData::Context.new({}), :length => 6)
  assert_raise(BinData::CapabilityError) { BinDataDelayedTests::Automatic.read(reader) }
  record = BinDataDelayedTests::Automatic.new(:data_offset => 4, :data_length => 2, :payload => 'ab')
  sink = Class.new do
    def write(bytes); bytes.bytesize; end
  end.new
  assert_raise(BinData::CapabilityError) { record.write_direct(sink) }
end

assert('malformed delayed targets and truncated values have explicit bounded errors') do
  ["\x07\x02\0\0ab".b, "\x05\x02\0\0ab".b].each do |wire|
    assert_raise(BinData::DecodeError) { BinDataDelayedTests::Automatic.read(wire) }
  end
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    delayed_io :payload, :read_abs_offset => lambda { -1 }, :type => :uint8
  end
  assert_raise(BinData::DecodeError) { klass.read('a') }
  assert_raise(BinData::EncodeError) { klass.new.to_binary_s }
end

assert('delayed tasks and seek restoration are bounded before issuing extra passes') do
  record = BinDataDelayedTests::Automatic.new(:data_offset => 4, :data_length => 2, :payload => 'ab')
  assert_raise(BinData::LimitError) { record.to_binary_s(:max_deferred_tasks => 0) }
  assert_raise(BinData::LimitError) { record.to_binary_s(:max_seeks => 1) }
  assert_raise(BinData::LimitError) { record.to_binary_s(:max_output_extent => 5) }
  reader = BinData::Reader.new("\x04\x02\0\0ab".b, BinData::Context.new(:max_deferred_tasks => 1))
  explicit = BinDataDelayedTests::Explicit.read(reader)
  explicit.payload.read_now!
  assert_raise(BinData::LimitError) { explicit.payload.read_now! }
  assert_equal 'ab'.b, explicit.payload.snapshot
end

assert('standalone delayed values support typed callback passes and prototype isolation') do
  value = BinData::DelayedIO.new(:type => :uint16be, :read_abs_offset => 2)
  assert_equal 0, value.snapshot
  value.read_exact("\0\0\x12\x34".b) { |item| item.read_now! }
  assert_equal 0x1234, value.snapshot
  assert_equal 2, value.num_bytes
  assert_equal "\0\0\x12\x34".b, value.to_binary_s { |item| item.write_now! }
  fresh = value.new
  assert_equal 0, fresh.snapshot
  assert_raise(BinData::CapabilityError) { fresh.read_now! }
  assert_equal 0x1234, value.snapshot
end

assert('delayed bytes align after packed headers without changing their literal layout') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    bit3 :flags
    delayed_io :payload, :read_abs_offset => 1, :type => :uint8
  end
  record = klass.new(:flags => 5, :payload => 0x42)
  assert_equal "\xa0\x42".b, record.to_binary_s
  assert_equal({ :flags => 5, :payload => 0x42 }, klass.read_exact("\xa0\x42".b).snapshot)
end

assert('failed delayed callback reads leave the prior record and callback identity intact') do
  record = BinDataDelayedTests::Explicit.new(:data_offset => 3, :data_length => 1, :payload => 'z')
  before = record.snapshot
  assert_raise(RuntimeError) do
    record.read("\x04\x02\0\0ab".b) do |item|
      assert_true item.equal?(record)
      item.payload.read_now!
      raise RuntimeError, 'callback failed'
    end
  end
  assert_equal before, record.snapshot
end
