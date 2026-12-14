module CompoundTypeExamples
  class Payload < BinData::Record
    uint16le :tag
    count_bytes_remaining :remaining_count
    rest :data
  end

  class Frame < BinData::Record
    uint8 :payload_size
    buffer :payload, :type => Payload, :length => :payload_size
    uint8 :trailer
  end

  class ForwardInput
    attr_reader :offset
    def initialize(bytes)
      @bytes, @offset = bytes, 0
    end
    def read(count)
      count = 1 if count > 1
      result = @bytes.byteslice(@offset, count)
      @offset += result.bytesize if result
      result
    end
  end
end

assert('recursive array descriptors encode independent row and byte-string fixtures') do
  klass = Class.new(BinData::Record) do
    array :rows, :type => [:array, {:type => [:string, {:length => 2}], :initial_length => 2}],
                 :initial_length => 2
  end
  rows = [['ab', "c\0"], ['de', 'fg']]
  object = klass.new(:rows => rows)
  expected = "abc\0defg".b
  assert_equal expected, object.to_binary_s
  assert_equal rows, klass.read_exact(expected).snapshot[:rows]
  detached = object.snapshot
  detached[:rows][0][0] << 'changed'
  assert_equal expected, object.to_binary_s
end

assert('recursive arrays share aggregate element and depth budgets') do
  klass = Class.new(BinData::Record) do
    array :rows, :type => [:array, {:type => :uint8, :initial_length => 2}], :initial_length => 2
  end
  object = klass.new(:rows => [[1, 2], [3, 4]])
  assert_equal "\x01\x02\x03\x04".b, object.to_binary_s(:max_total_elements => 6, :max_depth => 3)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_total_elements => 5) }
  assert_raise(BinData::LimitError) { klass.read("\x01\x02\x03\x04", :max_total_elements => 5) }
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_depth => 2) }
end

assert('recursive array defaults are independently allocated and bounded before expansion') do
  klass = Class.new(BinData::Record) do
    array :rows, :type => [:array, {:type => :uint8, :initial_length => 3}], :initial_length => 2
  end
  first, second = klass.new, klass.new
  first.rows[0][0] = 9
  assert_equal [[0, 0, 0], [0, 0, 0]], second.rows
  assert_equal [0, 0, 0], first.rows[1]
  assert_raise(BinData::LimitError) { klass.new.to_binary_s(:max_total_elements => 7) }
  assert_equal "\0".b * 6, klass.new.to_binary_s(:max_total_elements => 8)
end

assert('nested array parameters resolve earlier fields in the containing record') do
  klass = Class.new(BinData::Record) do
    uint8 :width
    array :rows, :type => [:array, {:type => :uint8, :initial_length => :width}], :initial_length => 2
  end
  expected = "\x02\x01\x02\x03\x04".b
  assert_equal [[1, 2], [3, 4]], klass.read_exact(expected).rows
  assert_equal expected, klass.new(:width => 2, :rows => [[1, 2], [3, 4]]).to_binary_s
end

assert('nested descriptor references and malformed schemas fail clearly') do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      array :data, :type => [:string, {:length => :later}], :initial_length => 1
      uint8 :later
    end.new
  end
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { array :data, :type => [:string, {:length => -1}], :initial_length => 1 }.new
  end
  recursive = [:array, {:initial_length => 1}]
  recursive[1][:type] = recursive
  assert_raise(BinData::SchemaError) { BinData.type(recursive) }
  assert_raise(BinData::SchemaError) { BinData.type([:uint8]) }
end

assert('array type assertions and computed values cannot silently succeed') do
  checked = Class.new(BinData::Record) do
    array :values, :type => [:uint8, {:assert => 3}], :initial_length => 1
  end
  assert_equal [3], checked.read_exact("\x03").values
  assert_raise(BinData::DecodeError) { checked.read("\x04") }
  assert_raise(BinData::EncodeError) { checked.new(:values => [4]).to_binary_s }
  computed = Class.new(BinData::Record) do
    array :values, :type => [:uint8, {:value => 7}], :initial_length => 2
  end
  assert_equal "\x07\x07".b, computed.new.to_binary_s
  assert_raise(BinData::DecodeError) { computed.read("\x07\x08") }
  assert_raise(BinData::EncodeError) { computed.new(:values => [7, 8]).to_binary_s }
end

assert('registered scalar classes work as fields and recursive array element types') do
  BinData.register(:three_byte_number, BinData::Uint24be)
  klass = Class.new(BinData::Record) do
    three_byte_number :number
    array :others, :type => [:three_byte_number, {:overflow => :wrap}], :initial_length => 1
  end
  object = klass.new(:number => 0x123456, :others => [0x1000001])
  assert_equal "\x12\x34\x56\0\0\x01".b, object.to_binary_s
  assert_equal 0x123456, object.number
  assert_equal [1], object.others
  assert_raise(BinData::SchemaError) { BinData.register(:three_byte_number, BinData::Uint16be) }
  assert_raise(BinData::SchemaError) { BinData.register(:uint8, BinData::Uint16be) }
end

assert('descriptor metadata is immutable and does not retain mutable type parameter pairs') do
  params = {:length => 2}
  spec = [:string, params]
  descriptor = BinData.type(:array, :type => spec, :initial_length => 1)
  params[:length] = 999
  spec[0] = :uint8
  klass = Class.new(BinData::Record) { field descriptor, :items }
  assert_equal 'ab'.b, klass.new(:items => ['ab']).to_binary_s
  assert_true descriptor.frozen?
  assert_true descriptor.options.frozen?
  assert_true descriptor.type.frozen?
  assert_true descriptor.type.options.frozen?
end

assert('fixed buffers isolate rest and remaining bytes from subsequent fields') do
  bytes = "\x04\x34\x12AB\x7f".b
  object = CompoundTypeExamples::Frame.read_exact(bytes)
  assert_equal 0x1234, object.payload.tag
  assert_equal 2, object.payload.remaining_count
  assert_equal 'AB'.b, object.payload.data
  assert_equal 0x7f, object.trailer
  assert_equal bytes, object.to_binary_s(:max_bytes => 6)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_bytes => 5) }
  assert_raise(BinData::LimitError) { CompoundTypeExamples::Frame.read(bytes, :max_bytes => 5) }
end

assert('buffer boundaries are enforced even when the enclosing input has more bytes') do
  assert_raise(BinData::TruncatedError) { CompoundTypeExamples::Frame.read("\x01\x34\x12AB\x7f") }
  assert_raise(BinData::TruncatedError) { CompoundTypeExamples::Frame.read("\x09\x34\x12AB\x7f") }
  object = CompoundTypeExamples::Frame.new(:payload_size => 1, :payload => {:tag => 4}, :trailer => 5)
  assert_raise(BinData::EncodeError) { object.to_binary_s }
end

assert('strict buffers reject under-consumption and optional padding remains bounded') do
  exact = Class.new(BinData::Record) { buffer :number, :type => :uint8, :length => 3 }
  assert_raise(BinData::TruncatedError) { exact.read("\x01\0\0") }
  assert_raise(BinData::EncodeError) { exact.new(:number => 1).to_binary_s }
  padded = Class.new(BinData::Record) do
    buffer :number, :type => :uint8, :length => 3, :exact => false
    uint8 :trailer
  end
  assert_equal "\x01\0\0\x07".b, padded.new(:number => 1, :trailer => 7).to_binary_s
  assert_equal({:number => 1, :trailer => 7}, padded.read_exact("\x01\x02\x03\x07").snapshot)
  assert_raise(BinData::TruncatedError) { padded.read("\x01") }
end

assert('zero-length buffers consume no input and nested buffers retain independent bounds') do
  empty = Class.new(BinData::Record)
  klass = Class.new(BinData::Record) do
    buffer :nothing, :type => empty, :length => 0
    buffer :number, :type => [:buffer, {:type => :uint16be, :length => 2}], :length => 2
    uint8 :trailer
  end
  assert_equal "\x12\x34\x05".b, klass.new(:number => 0x1234, :trailer => 5).to_binary_s
  assert_equal 0x1234, klass.read_exact("\x12\x34\x05").number
end

assert('records and standalone values reuse an existing Reader and its exact budget') do
  source = CompoundTypeExamples::ForwardInput.new("\x34\x12AB")
  context = BinData::Context.new(:max_bytes => 4)
  reader = BinData::Reader.new(source, context, :length => 4)
  number = BinData::Uint16le.read(reader)
  tail = Class.new(BinData::Record) { rest :data }.read(reader)
  assert_equal 0x1234, number.snapshot
  assert_equal 'AB'.b, tail.data
  assert_equal 4, context.bytes
  assert_equal 4, reader.offset
  assert_raise(ArgumentError) { number.read(reader, :max_bytes => 10) }
end

assert('rest rejects an unknown-size stream without consuming any bytes') do
  source = CompoundTypeExamples::ForwardInput.new('abc')
  klass = Class.new(BinData::Record) { rest :data }
  assert_raise(BinData::CapabilityError) { klass.read(source) }
  assert_equal 0, source.offset
  assert_equal 'abc'.b, klass.read_exact('abc').data
end

assert('buffered mutable array integers preserve overflow-normalized snapshots') do
  klass = Class.new(BinData::Record) do
    array :items, :type => [:buffer, {:type => [:uint8, {:overflow => :wrap}], :length => 1}], :initial_length => 1
  end
  object = klass.new(:items => [0])
  object.items[0] = 257
  assert_equal [1], object.snapshot[:items]
  assert_equal [1], object.items
  assert_equal "\x01".b, object.to_binary_s
end

assert('already normalized frozen arrays remain readable and serializable') do
  klass = Class.new(BinData::Record) do
    array :items, :type => [:array, {:type => :uint8, :initial_length => 2}], :initial_length => 1
  end
  object = klass.new(:items => [[1, 2]])
  object.items[0].freeze
  object.items.freeze
  assert_equal [[1, 2]], object.items
  assert_equal({:items => [[1, 2]]}, object.snapshot)
  assert_equal "\x01\x02".b, object.to_binary_s
end

assert('cyclic mutable defaults fail within the depth budget') do
  cyclic = []
  cyclic << cyclic
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint8, :initial_length => 1, :initial_value => cyclic
  end
  assert_raise(BinData::LimitError) { klass.new.to_binary_s(:max_depth => 5) }
end

assert('lazy compound defaults check depth before constructing child records') do
  counted = Class.new(BinData::Record) do
    class << self; attr_accessor :created; end
    self.created = 0
    uint8 :number
    def initialize(values = {})
      self.class.created += 1
      super(values)
    end
  end
  klass = Class.new(BinData::Record) { array :items, :type => counted, :initial_length => 4 }
  assert_raise(BinData::LimitError) { klass.new.to_binary_s(:max_depth => 1) }
  assert_equal 0, counted.created
  buffered = Class.new(BinData::Record) { buffer :payload, :type => counted, :length => 1 }
  assert_raise(BinData::LimitError) { buffered.new.to_binary_s(:max_depth => 2) }
  assert_equal 0, counted.created
  initial = counted.new
  counted.created = 0
  copied = Class.new(BinData::Record) { record :payload, :type => counted, :initial_value => initial }
  assert_raise(BinData::LimitError) { copied.new.to_binary_s(:max_depth => 1) }
  assert_equal 0, counted.created
end

assert('buffered computed lengths validate after later fields are decoded') do
  klass = Class.new(BinData::Record) do
    buffer :data_length, :type => [:uint8, {:value => lambda { data.bytesize }}], :length => 1
    string :data, :read_length => :data_length
  end
  object = klass.new(:data => 'AB')
  assert_equal 2, object.data_length
  assert_equal "\x02AB".b, object.to_binary_s
  assert_equal({:data_length => 2, :data => 'AB'.b}, klass.read_exact("\x02AB").snapshot)
  object.data << 'C'
  assert_equal 3, object.data_length
  assert_equal "\x03ABC".b, object.to_binary_s
  assert_raise(ArgumentError) { object.data_length = 8 }
end

assert('huge metadata cannot alias a small native integer through VM equality') do
  huge = (1 << 128)
  assert_raise(BinData::SchemaError) { BinData.type(:uint24le, :bits => huge + 24) }
  klass = Class.new(BinData::Record) { string :data, :length => huge + 2 }
  assert_raise(BinData::LimitError) { klass.new(:data => 'AB').to_binary_s }
end
