module LifecycleExamples
  class HookByte < BinData::Uint8
    attr_reader :shared_token, :shared_calls, :instance_calls, :scratch

    protected

    def initialize_shared_instance
      super
      @shared_token = Object.new
      @shared_calls = (@shared_calls || 0) + 1
    end

    def initialize_instance
      super
      @instance_calls = (@instance_calls || 0) + 1
      @scratch = []
    end
  end

  class HookRecord < BinData::Record
    uint8 :marker, :initial_value => 7
    attr_reader :shared_token, :scratch

    protected

    def initialize_shared_instance
      super
      @shared_token = Object.new
    end

    def initialize_instance
      super
      @scratch = []
    end
  end

  class SizedCodec < BinData::BasePrimitive
    mandatory_parameter :reported_size
    attr_reader :write_calls

    private

    def initialize_instance
      super
      @write_calls = 0
    end

    def sensible_default; 0; end
    def read_and_return_value(io); io.readbytes(1).getbyte(0); end
    def value_to_binary_string(value)
      @write_calls += 1
      value.chr.b
    end
    def do_num_bytes; eval_parameter(:reported_size); end
  end

  class PackedWord < BinData::Primitive
    uint8 :high
    uint8 :low
    private
    def get; high * 256 + low; end
    def set(number)
      self.high = number >> 8
      self.low = number & 255
    end
  end

  class Sink
    attr_reader :bytes
    def initialize; @bytes = ''.b; end
    def write(bytes)
      return 0 if bytes.empty?
      @bytes << bytes.byteslice(0, 1)
      1
    end
  end
end

assert('all standalone and compound data objects share the Base lifecycle') do
  assert_true BinData::Uint8.new.is_a?(BinData::Base)
  assert_true BinData::Record.new.is_a?(BinData::Base)
  assert_true BinData::Array.new(:type => :uint8).is_a?(BinData::Base)
  assert_true BinData::Rest.new.is_a?(BinData::Base)
  object = LifecycleExamples::HookByte.new(9, :initial_value => 3)
  assert_equal 1, object.shared_calls
  assert_equal 1, object.instance_calls
  object.scratch << 1
  object.clear
  assert_equal 1, object.shared_calls
  assert_equal 2, object.instance_calls
  assert_equal [], object.scratch
  assert_equal 3, object.value
  assert_true object.clear?
end

assert('scalar prototype new shares initialization state and resets values independently') do
  prototype = LifecycleExamples::HookByte.new(9, :initial_value => 3)
  prototype.scratch << 4
  first = prototype.new
  second = prototype.new(12)
  assert_true prototype.shared_token.equal?(first.shared_token)
  assert_true prototype.descriptor.equal?(first.descriptor)
  assert_equal 1, first.shared_calls
  assert_equal 2, first.instance_calls
  assert_equal [], first.scratch
  assert_equal 3, first.value
  assert_equal 12, second.value
  assert_equal 9, prototype.value
  first.scratch << 8
  assert_equal [4], prototype.scratch
  assert_equal [], second.scratch
  assert_true first.clear?
  assert_false second.clear?
  assert_equal 0, BinData::Uint8.new(nil).value
end

assert('record lifecycle resets values and reuses shared state during transactional reads') do
  object = LifecycleExamples::HookRecord.new(:marker => 10)
  shared = object.shared_token
  object.scratch << 1
  copy = object.new
  assert_true shared.equal?(copy.shared_token)
  assert_equal 7, copy.marker
  assert_equal [], copy.scratch
  assert_true copy.clear?
  assert_false object.clear?
  object.clear
  assert_equal 7, object.marker
  assert_equal [], object.scratch
  assert_true object.clear?
  object.read_exact("\x2a")
  assert_equal 42, object.marker
  assert_false object.clear?
  assert_true shared.equal?(object.shared_token)
  object.clear
  assert_true object.clear?
  nested = Class.new(BinData::Record) { record :entry, :type => LifecycleExamples::HookRecord }
  decoded = nested.read_exact("\x2a")
  assert_false decoded.entry.clear?
  decoded.entry.clear
  assert_true decoded.entry.clear?
end

assert('record and scalar prototypes are usable as independent configured type specifications') do
  number = BinData::Uint16le.new(99, :initial_value => 7)
  record = LifecycleExamples::HookRecord.new(:marker => 12)
  schema = Class.new(BinData::Record) do
    field number, :number
    field record, :record
    array :more, :type => number, :initial_length => 2
  end
  first, second = schema.new, schema.new
  assert_equal({:number => 7, :record => {:marker => 7}, :more => [7, 7]}, first.snapshot)
  first.record.marker = 20
  first.more[0] = 21
  assert_equal 7, second.record.marker
  assert_equal [7, 7], second.more
  assert_equal "\x07\x00\x14\x15\x00\x07\x00".b, first.to_binary_s
  assert_equal 99, number.value
  assert_equal 12, record.marker
  assert_raise(BinData::SchemaError) { BinData.type(number, :initial_value => 1) }
end

assert('prototype parent binding and parameter scopes remain lazy') do
  parent_type = Class.new(BinData::Record) { uint8 :width }
  left, right = parent_type.new(:width => 2), parent_type.new(:width => 3)
  prototype = BinData::String.new({:length => :width}, left)
  copy = prototype.new('abc', right)
  assert_equal 'abc'.b, copy.to_binary_s
  assert_equal 3, copy.eval_parameter(:length)
  assert_true copy.has_parameter?(:length)
  assert_equal :width, copy.get_parameter(:length)
  assert_equal 4, copy.eval_parameter(:length, :width => 4)
  assert_equal 3, copy.eval_parameter(:length)
  assert_equal 2, prototype.eval_parameter(:length)
  assert_raise(BinData::SchemaError) { copy.eval_parameter(:unknown) }
end

assert('custom sizing hooks run without encoding and remain bounded') do
  object = LifecycleExamples::SizedCodec.new(7, :reported_size => 2.125)
  assert_equal 3, object.num_bytes
  assert_equal 0, object.write_calls
  assert_raise(BinData::LimitError) { object.num_bytes(:max_bytes => 2) }
  assert_equal 0, object.write_calls
  assert_equal "\x07".b, object.to_binary_s
  assert_equal 1, object.write_calls
  assert_raise(BinData::EncodeError) { LifecycleExamples::SizedCodec.new(:reported_size => -1).num_bytes }
  assert_raise(BinData::EncodeError) { LifecycleExamples::SizedCodec.new(:reported_size => '3').num_bytes }
  assert_equal 0, LifecycleExamples::SizedCodec.new(:reported_size => 0).num_bytes
  record = Class.new(BinData::Record) do
    uint8 :payload
    def do_num_bytes; 2.125; end
  end.new(:payload => 7)
  assert_equal 3, record.num_bytes
  assert_equal "\x07".b, record.to_binary_s
  assert_raise(BinData::LimitError) { record.num_bytes(:max_bytes => 2) }
end

assert('read callbacks preserve receiver identity and roll back scalar and custom hook state') do
  object = BinData::Uint8.new(9)
  assert_raise(RuntimeError) do
    object.read("\x03") do |received|
      assert_true received.equal?(object)
      assert_equal 3, received.value
      raise 'callback failure'
    end
  end
  assert_equal 9, object.value
  primitive = Class.new(BinData::BasePrimitive) do
    attr_reader :last_octet
    def sensible_default; 0; end
    def read_and_return_value(io)
      @last_octet = io.readbytes(1).getbyte(0)
    end
    def value_to_binary_string(number); number.chr.b; end
  end.new(9)
  primitive.read("\x03") do |received|
    assert_true received.equal?(primitive)
    assert_equal 3, received.last_octet
  end
  assert_equal 3, primitive.last_octet
  assert_raise(BinData::DecodeError) { primitive.read_exact("\x08x") }
  assert_equal 3, primitive.last_octet
  assert_equal 3, primitive.value
  assert_raise(RuntimeError) do
    primitive.read("\x04") do |received|
      assert_equal 4, received.last_octet
      raise 'callback failure'
    end
  end
  assert_equal 3, primitive.last_octet
  assert_equal 3, primitive.value
  packed = LifecycleExamples::PackedWord.new(4660)
  assert_raise(RuntimeError) do
    packed.read("\x02\x01") do |received|
      assert_true received.equal?(packed)
      assert_equal 2, received.high
      raise 'callback failure'
    end
  end
  assert_equal 18, packed.high
  assert_equal 52, packed.low
end

assert('Primitive prototype resets private wire storage before reassignment') do
  prototype = LifecycleExamples::PackedWord.read_exact("\x12\x34")
  copy = prototype.new
  assert_equal 0, copy.value
  assert_equal 0, copy.high
  assert_equal 0, copy.low
  copy.assign(513)
  assert_equal "\x02\x01".b, copy.to_binary_s
  assert_equal 18, prototype.high
  assert_equal 52, prototype.low
  prototype.clear
  assert_equal "\0\0".b, prototype.to_binary_s
end

assert('scalar read and write callbacks receive the completed data object') do
  received = []
  object = BinData::Uint16le.read_exact("\x34\x12") { |item| received << item.value }
  assert_equal [4660], received
  assert_equal "\x34\x12".b, object.to_binary_s { |item| received << item.value }
  sink = LifecycleExamples::Sink.new
  assert_true object.write(sink) { |item| received << item.value }.equal?(object)
  assert_equal "\x34\x12".b, sink.bytes
  assert_equal [4660, 4660, 4660], received
  assert_equal '3412', object.to_hex
  assert_true BinData::Bit3.new.bit_aligned?
  assert_false object.bit_aligned?
end

assert('standalone writes share Writer bit state and checked direct stream output') do
  writer = BinData::Writer.new(BinData::Context.new({}))
  BinData::Bit3.new(5).write(writer)
  BinData::Bit5.new(13).write(writer)
  LifecycleExamples::PackedWord.new(4660).write(writer)
  assert_equal "\xad\x12\x34".b, writer.bytes
  sink = LifecycleExamples::Sink.new
  LifecycleExamples::PackedWord.new(4660).write_direct(sink)
  assert_equal "\x12\x34".b, sink.bytes
  sink = LifecycleExamples::Sink.new
  BinData::Bit3.new(5).write_direct(sink)
  assert_equal "\xa0".b, sink.bytes
  assert_raise(ArgumentError) { BinData::Uint8.new.write(writer, :max_bytes => 1) }
end
