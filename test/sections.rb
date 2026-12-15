# Literal wire fixtures exercise transformed domains independently of round trips.
module BinDataSectionTests
  class ForwardInput
    attr_reader :position, :calls
    def initialize(bytes, chunk = 1)
      @bytes, @chunk, @position, @calls = bytes, chunk, 0, 0
    end
    def read(count)
      @calls += 1
      return nil if @position >= @bytes.bytesize
      count = @chunk if count > @chunk
      bytes = @bytes.byteslice(@position, count)
      @position += bytes.bytesize
      bytes
    end
  end

  class CountedIdentity < BinData::IO::Transform
    attr_reader :reads
    def initialize
      super
      @reads = 0
    end
    def read(count)
      @reads += 1
      chain_read(count)
    end
  end

  class OneByte < BinData::IO::Transform
    def read(count); chain_read(count > 1 ? 1 : count); end
  end

  # Each encoded pair is a nonzero repetition count followed by its byte.
  # This small provider demonstrates the bounded generic interface; it is not
  # installed as a production compression codec.
  class Runs < BinData::IO::Transform
    transform_changes_stream_length!
    def initialize
      super
      @left, @byte = 0, 0
    end
    def read(count)
      output = ''.b
      while output.bytesize < count
        if @left == 0
          pair = chain_read(2)
          break if pair.nil?
          @left, @byte = pair.getbyte(0), pair.getbyte(1)
          raise BinData::DecodeError, 'zero-length run' if @left == 0
        end
        take = count - output.bytesize
        take = @left if take > @left
        check_decoded_bytes(output.bytesize + take)
        output << @byte.chr.b * take
        @left -= take
      end
      output.empty? ? nil : output
    end
    def after_read_transform
      raise BinData::DecodeError, 'unconsumed decoded run' if @left != 0
    end
    def write(bytes)
      position = 0
      while position < bytes.bytesize
        value, count = bytes.getbyte(position), 1
        while count < 255 && position + count < bytes.bytesize && bytes.getbyte(position + count) == value
          count += 1
        end
        check_encoded_bytes(2)
        chain_write(count.chr.b + value.chr.b)
        position += count
      end
    end
  end

  class Frame < BinData::IO::Transform
    transform_changes_stream_length!
    def initialize(direction, events)
      super()
      @direction, @events = direction, events
    end
    def before_transform
      @events << :before
      if @direction == :read
        raise BinData::DecodeError, 'invalid frame prefix' unless chain_read(1) == '['
      else
        chain_write('[')
      end
    end
    def read(count)
      @events << :read
      chain_read(count)
    end
    def write(bytes)
      @events << :write
      chain_write(bytes)
    end
    def after_read_transform
      @events << :after_read
      raise BinData::DecodeError, 'invalid frame suffix' unless chain_read(1) == ']'
    end
    def after_write_transform
      @events << :after_write
      chain_write(']')
    end
  end

  class HookFailure < BinData::IO::Transform
    attr_reader :events
    def initialize(stage)
      super()
      @stage, @events = stage, []
    end
    def visit(stage)
      @events << stage
      raise RuntimeError, "transform #{stage}" if @stage == stage
    end
    def before_transform; visit(:before); end
    def read(count); visit(:read); chain_read(count); end
    def write(bytes); visit(:write); chain_write(bytes); end
    def after_read_transform; visit(:after_read); end
    def after_write_transform; visit(:after_write); end
  end

  class Reread < BinData::BasePrimitive
    def sensible_default; ''.b; end
    def read_and_return_value(io)
      io.readbytes(2)
      io.seek_to_abs_offset(0)
      io.readbytes(2)
    end
    def value_to_binary_string(value); value; end
  end

  class SizedSection < BinData::Section
    mandatory_parameter :width
    default_parameter :key => 255, :transform => lambda { BinData::Transform::Xor.new(eval_parameter(:key)) }
    string :read_length => :width
  end

  def self.string_options(count, factory = nil)
    { :type => [:string, {:read_length => count}],
      :transform => factory || lambda { BinData::Transform::Identity.new } }
  end
end

assert('standalone Section matches upstream XOR bytes and exposes its child value') do
  options = BinDataSectionTests.string_options(5, lambda { BinData::Transform::Xor.new(255) })
  object = BinData::Section.new('hello', options)
  bytes = "\x97\x9a\x93\x93\x90".b
  assert_equal bytes, object.to_binary_s
  assert_equal 5, object.num_bytes
  assert_equal 'hello', BinData::Section.read_exact(bytes, options).snapshot
  assert_equal 'HELLO', object.upcase
  object[0] = 'H'
  assert_equal 'Hello', object.snapshot
  assert_false object.clear?
  object.clear
  assert_true object.clear?
  assert_equal ''.b, object.snapshot
end

assert('Section uses fresh transform factories for every read write and size traversal') do
  instances = []
  options = BinDataSectionTests.string_options(1, lambda do
    transform = BinDataSectionTests::CountedIdentity.new
    instances << transform
    transform
  end)
  object = BinData::Section.new('a', options)
  assert_equal 'a', object.to_binary_s
  assert_equal 1, object.num_bytes
  assert_equal 'b', object.read('b').snapshot
  assert_equal 3, instances.length
  assert_equal [0, 0, 1], instances.map { |transform| transform.reads }
  instances.each { |transform| assert_raise(BinData::CursorError) { transform.__send__(:chain_offset) } }
  reused = BinData::Transform::Identity.new
  object = BinData::Section.new('x', BinDataSectionTests.string_options(1, lambda { reused }))
  assert_equal 'x', object.to_binary_s
  assert_raise(BinData::SchemaError) { object.to_binary_s }
end

assert('inline section declarations expose compound fields and preserve surrounding bytes') do
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    section :body, :length => 3, :transform => lambda { BinData::Transform::Xor.new(255) } do
      uint16be :identifier
      uint8 :flags
    end
    uint8 :suffix
  end
  values = {:prefix => 1, :body => {:identifier => 0x1234, :flags => 0x56}, :suffix => 2}
  bytes = "\x01\xed\xcb\xa9\x02".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  decoded = klass.read_exact(bytes)
  assert_equal values, decoded.snapshot
  assert_equal 0x1234, decoded.body.identifier
  decoded.body.flags = 0x57
  assert_equal "\x01\xed\xcb\xa8\x02".b, decoded.to_binary_s
end

assert('standalone Section subclasses retain inline schemas defaults and parameters') do
  object = BinDataSectionTests::SizedSection.new('ab', :width => 2)
  assert_equal "\x9e\x9d".b, object.to_binary_s
  assert_equal 'ab', BinDataSectionTests::SizedSection.read_exact("\x9e\x9d".b, :width => 2).snapshot
  assert_equal 'ab', BinDataSectionTests::SizedSection.new('ab', :width => 2, :key => 0).to_binary_s
  child = Class.new(BinData::Section) do
    default_parameter :transform => lambda { BinData::Transform::Identity.new }
    uint8 :kind
  end
  extended = Class.new(child) { uint8 :tag }
  assert_equal "\x01".b, child.new(1).to_binary_s
  assert_equal "\x01\x02".b, extended.new({:kind => 1, :tag => 2}, {}).to_binary_s
  assert_raise(BinData::SchemaError) { child.uint8 :late }
end

assert('section factories and child expressions resolve array index and enclosing fields') do
  klass = Class.new(BinData::Record) do
    uint8 :key
    array :words, :initial_length => 2 do
      section :transform => lambda { BinData::Transform::Xor.new(key + index) } do
        string :length => lambda { index + 1 }
      end
    end
  end
  values = {:key => 1, :words => ['a', 'bc']}
  bytes = "\x01``a".b
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
end

assert('sections compose with buffers choices arrays and bounded rest values') do
  options = {:transform => lambda { BinData::Transform::Xor.new(255) }, :length => 3,
             :type => [:buffer, {:length => 3, :exact => false, :type => [:string, {:read_length => 2}]}]}
  assert_equal "\x9e\x9d\xff".b, BinData::Section.new('ab', options).to_binary_s
  assert_equal 'ab', BinData::Section.read_exact("\x9e\x9d\xff".b, options).snapshot
  choice = Class.new(BinData::Choice) do
    section 1, :transform => lambda { BinData::Transform::Identity.new } do
      array :type => :uint8, :initial_length => 2
    end
    uint8 2
  end
  assert_equal "\x01\x02".b, choice.new([1, 2], :selection => 1).to_binary_s
  rest_options = {:transform => lambda { BinData::Transform::Identity.new }, :type => :rest, :length => 3}
  assert_equal 'abc', BinData::Section.read_exact('abc', rest_options).snapshot
end

assert('cached section array access does not charge parsed elements twice') do
  options = {:transform => lambda { BinData::Transform::Identity.new },
             :type => [:array, {:type => :uint8, :initial_length => 2}],
             :assert => lambda { |items| items.length == 2 }}
  object = BinData::Section.new(options)
  object.read_exact("\x01\x02".b, :max_total_elements => 2) do |staged|
    assert_equal 2, staged.value.length
  end
  assert_equal [1, 2], object.snapshot
end

assert('nested sections share operation counters while keeping distinct byte domains') do
  klass = Class.new(BinData::Section) do
    default_parameter :transform => lambda { BinData::Transform::Xor.new(32) }, :length => 4
    uint8 :prefix
    section :word, :length => 2, :transform => lambda { BinData::Transform::Xor.new(255) } do
      string :length => 2
    end
    uint8 :suffix
  end
  values = {:prefix => 1, :word => 'hi', :suffix => 2}
  bytes = "\x21\xb7\xb6\x22".b
  object = klass.new(values, {})
  context = BinData::Context.new(:max_bytes => 10, :max_transform_encoded_bytes => 6, :max_transform_decoded_bytes => 6)
  writer = BinData::Writer.new(context)
  object.write(writer)
  assert_equal bytes, writer.bytes
  assert_equal 10, context.bytes
  assert_equal 6, context.transform_count(:encoded)
  assert_equal 6, context.transform_count(:decoded)
  context = BinData::Context.new(:max_bytes => 10, :max_transform_encoded_bytes => 6, :max_transform_decoded_bytes => 6)
  reader = BinData::Reader.new(bytes, context)
  assert_equal values, klass.new.read(reader).snapshot
  assert_equal 10, context.bytes
  assert_equal 6, context.transform_count(:encoded)
  assert_equal 6, context.transform_count(:decoded)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_transform_encoded_bytes => 5) }
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_transform_decoded_bytes => 5) }
  assert_raise(BinData::LimitError) { klass.read(bytes, {}, :max_bytes => 9) }
end

assert('decoded layout positions are local while enclosing fields retain encoded positions') do
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    section :body, :length => 6, :transform => lambda { BinData::Transform::Identity.new } do
      bit3 :flags
      uint8 :number, :byte_align => 4
      uint8 :tail
    end
    uint8 :suffix
  end
  values = {:prefix => 1, :body => {:flags => 5, :number => 2, :tail => 3}, :suffix => 4}
  bytes = "\x01\xa0\0\0\0\x02\x03\x04".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  assert_equal 1, object.field_offset(:body)
  assert_equal 7, object.field_offset(:suffix)
  assert_equal 0, object.body.abs_offset
  assert_equal 4, object.body.field_offset(:number, :absolute => true)
  reader = BinData::Reader.new('zz' + bytes, BinData::Context.new({}))
  reader.skip(2)
  decoded = klass.read(reader)
  assert_equal values, decoded.snapshot
  assert_equal 3, decoded.field_offset(:body, :absolute => true)
  assert_equal 0, decoded.body.abs_offset
  assert_equal 4, decoded.body.field_offset(:number, :absolute => true)
end

assert('automatic delayed fields run inside section domains before transform finalizers') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :prefix
    section :body, :length => 4, :decoded_length => 4,
      :transform => lambda { BinData::Transform::Xor.new(255) } do
      uint8 :data_offset
      delayed_io :payload, :read_abs_offset => :data_offset, :type => :uint8
      skip :length => 3
    end
    uint8 :suffix
  end
  values = {:prefix => 0x11, :body => {:data_offset => 3, :payload => 0x55}, :suffix => 0x66}
  bytes = "\x11\xfc\xff\xff\xaa\x66".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  decoded = klass.read_exact(bytes)
  assert_equal values, decoded.snapshot
  assert_equal 3, decoded.body.payload.abs_offset
  assert_equal 3, decoded.body.field_offset(:payload)
  assert_equal 1, decoded.field_offset(:body)
  assert_equal bytes, decoded.to_binary_s
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_seeks => 0) }
  assert_raise(BinData::CapabilityError) { klass.read(BinDataSectionTests::ForwardInput.new(bytes)) }
end

assert('delayed section reads require live seekable transforms and reject decoded escape') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    section :body, :length => 2, :decoded_length => 3,
      :transform => lambda { BinDataSectionTests::Runs.new } do
      uint8 :marker
      delayed_io :payload, :read_abs_offset => 2, :type => :uint8
      skip :length => 2
    end
  end
  assert_raise(BinData::CapabilityError) { klass.read_exact("\x03A".b) }
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    section :body, :length => 2, :decoded_length => 2,
      :transform => lambda { BinData::Transform::Identity.new } do
      uint8 :marker
      delayed_io :payload, :read_abs_offset => 2, :type => :uint8
      uint8 :tail
    end
    uint8 :suffix
  end
  assert_raise(BinData::TruncatedError) { klass.read_exact('abc') }
  explicit = Class.new(BinData::Record) do
    section :body, :length => 1, :transform => lambda { BinData::Transform::Identity.new } do
      uint8 :marker
      delayed_io :payload, :read_abs_offset => 0, :type => :uint8
    end
  end
  object = explicit.read_exact('a')
  assert_raise(BinData::CursorError) { object.body.payload.read_now! }
end

assert('decoded delayed output can exceed the encoded output extent before compression') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    section :body, :length => 2, :transform => lambda { BinDataSectionTests::Runs.new } do
      string :text, :length => 10
      delayed_io :last, :read_abs_offset => 9, :type => :uint8
    end
  end
  object = klass.new(:body => {:text => 'AAAAAAAAAA', :last => 65})
  assert_equal "\x0aA".b, object.to_binary_s(:max_output_extent => 2, :max_transform_decoded_bytes => 11)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_output_extent => 2, :max_transform_decoded_bytes => 10) }
end

assert('failed transformed delayed seeks preserve the limit error and prior typed value') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    section :body, :length => 4, :transform => lambda { BinData::Transform::Identity.new } do
      uint8 :data_offset
      delayed_io :payload, :read_abs_offset => :data_offset, :type => :uint8
      skip :length => 3
    end
  end
  object = klass.read_exact("\x01\x07\0\0".b)
  before = object.snapshot
  [{:max_seeks => 3}, {:max_transform_work => 20}].each do |limits|
    reader = BinData::Reader.new("\x01\x09\0\0".b, BinData::Context.new(limits))
    assert_raise(BinData::LimitError) { object.read(reader) }
    assert_equal before, object.snapshot
  end
end

assert('length-changing transforms distinguish exact encoded and decoded extents') do
  options = {:transform => lambda { BinDataSectionTests::Runs.new }, :length => 4,
             :decoded_length => 5, :type => [:string, {:read_length => 5}]}
  bytes = "\x03A\x02B".b
  object = BinData::Section.new('AAABB', options)
  assert_equal bytes, object.to_binary_s
  assert_equal 4, object.num_bytes
  assert_equal 'AAABB', BinData::Section.read_exact(bytes, options).snapshot
  assert_equal bytes, object.to_binary_s(:max_output_extent => 4)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_output_extent => 3) }
  assert_raise(BinData::DecodeError) { BinData::Section.read_exact("\0A\x02B".b, options) }
  assert_raise(BinData::TruncatedError) { BinData::Section.read_exact("\x03A\x02".b, options) }
  assert_raise(BinData::DecodeError) { BinData::Section.read_exact("\x03A\x03B".b, options) }
end

assert('section fields expose encoded sizes for computed length prefixes') do
  klass = Class.new(BinData::Record) do
    uint8 :encoded_size, :value => lambda { body.num_bytes }
    section :body, :length => :encoded_size, :decoded_length => 5,
      :transform => lambda { BinDataSectionTests::Runs.new } do
      string :length => 5
    end
    uint8 :suffix
  end
  object = klass.new(:body => 'AAABB', :suffix => 9)
  bytes = "\x04\x03A\x02B\x09".b
  assert_equal bytes, object.to_binary_s
  assert_equal 4, object.body.num_bytes
  assert_equal 5, object.body.bytesize
  assert_equal "\x03A\x02B".b, object.body.to_binary_s
  assert_equal({:encoded_size => 4, :body => 'AAABB', :suffix => 9}, klass.read_exact(bytes).snapshot)
  object.body.assign('AAAAA')
  assert_equal 2, object.body.num_bytes
  assert_equal "\x02\x05A\x09".b, object.to_binary_s
  object.body.read_exact("\x05B".b)
  assert_equal 'BBBBB', object.body.snapshot
  assert_raise(BinData::DecodeError) { object.body.read("\x06B".b) }
  assert_equal 'BBBBB', object.body.snapshot
  copied = object.copy_with_context(BinData::Context.new({}))
  copied.body[0] = 'C'
  assert_equal 'BBBBB', object.body.snapshot
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_transform_decoded_bytes => 4) }
end

assert('compressed compound section sizes describe encoded bytes rather than child layout') do
  klass = Class.new(BinData::Record) do
    uint8 :encoded_size, :value => lambda { body.num_bytes }
    section :body, :length => :encoded_size, :decoded_length => 5,
      :transform => lambda { BinDataSectionTests::Runs.new } do
      uint8 :marker
      string :word, :length => 4
    end
  end
  object = klass.new(:body => {:marker => 65, :word => 'AAAA'})
  assert_equal "\x02\x05A".b, object.to_binary_s
  assert_equal 2, object.body.num_bytes
  assert_equal 5, object.body.value.num_bytes
  assert_equal 1, object.body.field_offset(:word)
  assert_equal object.snapshot, klass.read_exact("\x02\x05A".b).snapshot
end

assert('changing-length reads require an explicit encoded boundary') do
  options = {:transform => lambda { BinDataSectionTests::Runs.new }, :type => [:string, {:read_length => 3}]}
  assert_raise(BinData::SchemaError) { BinData::Section.read("\x03A".b, options) }
  assert_equal "\x03A".b, BinData::Section.new('AAA', options).to_binary_s
  options[:length] = 2
  assert_equal 'AAA', BinData::Section.read_exact("\x03A".b, options).snapshot
end

assert('transform lifecycle hooks can consume exact bounded prefixes and suffixes') do
  events = []
  options = {:transform => lambda { BinDataSectionTests::Frame.new(:read, events) },
             :length => 3, :decoded_length => 1, :type => :uint8}
  assert_equal 65, BinData::Section.read_exact('[A]', options).snapshot
  assert_equal [:before, :read, :after_read], events
  events.clear
  options[:transform] = lambda { BinDataSectionTests::Frame.new(:write, events) }
  assert_equal '[A]', BinData::Section.new(65, options).to_binary_s
  assert_equal [:before, :write, :after_write], events
  events.clear
  options[:transform] = lambda { BinDataSectionTests::Frame.new(:read, events) }
  object = BinData::Section.new(90, options)
  assert_raise(BinData::DecodeError) { object.read('[A!') }
  assert_equal 90, object.snapshot
  assert_equal [:before, :read, :after_read], events
end

assert('transform failures propagate unchanged release regions and preserve prior values') do
  [:before, :read, :after_read].each do |stage|
    transform = BinDataSectionTests::HookFailure.new(stage)
    object = BinData::Section.new('old', BinDataSectionTests.string_options(3, lambda { transform }).merge(:length => 3))
    reader = BinData::Reader.new('new!', BinData::Context.new({}))
    begin
      object.read(reader)
      raise 'expected transform failure'
    rescue RuntimeError => error
      assert_equal "transform #{stage}", error.message
    end
    assert_equal 'old', object.snapshot
    assert_raise(BinData::CursorError) { transform.__send__(:chain_offset) }
    assert_equal stage == :after_read ? 3 : 0, reader.offset
    assert_equal stage == :after_read ? '!' : 'n', reader.read(1)
    assert_false transform.events.include?(:after_read) unless stage == :after_read
  end
  [:before, :write, :after_write].each do |stage|
    transform = BinDataSectionTests::HookFailure.new(stage)
    object = BinData::Section.new('abc', BinDataSectionTests.string_options(3, lambda { transform }))
    assert_raise(RuntimeError) { object.to_binary_s }
    assert_raise(BinData::CursorError) { transform.__send__(:chain_offset) }
    assert_false transform.events.include?(:after_write) unless stage == :after_write
  end
end

assert('failed transformed compound reads leave enclosing record state unchanged') do
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    section :body, :length => 2, :transform => lambda { BinData::Transform::Identity.new } do
      uint8 :number
      uint8 :check, :assert => 7
    end
    uint8 :suffix
  end
  old = {:prefix => 1, :body => {:number => 2, :check => 7}, :suffix => 3}
  object = klass.new(old)
  assert_raise(BinData::DecodeError) { object.read("\x04\x05\x06\x08".b) }
  assert_equal old, object.snapshot
  assert_equal "\x01\x02\x07\x03".b, object.to_binary_s
end

assert('short transform and underlying reads are assembled exactly on forward streams') do
  options = BinDataSectionTests.string_options(4, lambda { BinDataSectionTests::OneByte.new }).merge(:length => 4)
  input = BinDataSectionTests::ForwardInput.new('abcd!')
  reader = BinData::Reader.new(input, BinData::Context.new({}))
  assert_equal 'abcd', BinData::Section.new(options).read(reader).snapshot
  assert_equal 4, input.position
  assert_equal '!', reader.read(1)
  options = BinDataSectionTests.string_options(4)
  assert_equal 'abcd', BinData::Section.new(options).read(BinDataSectionTests::ForwardInput.new('abcd')).snapshot
end

assert('unbounded identity sections recognize clean EOF without hiding partial values') do
  options = {:transform => lambda { BinData::Transform::Identity.new },
             :type => [:array, {:type => :uint16be, :read_until => :eof}]}
  input = BinDataSectionTests::ForwardInput.new("\x01\x02\x03\x04".b)
  assert_equal [0x0102, 0x0304], BinData::Section.new(options).read(input).snapshot
  bad = BinDataSectionTests::ForwardInput.new("\x01\x02\x03".b)
  assert_raise(BinData::TruncatedError) { BinData::Section.new(options).read(bad) }
end

assert('encoded section bounds reject overreads before touching adjacent bytes') do
  transform_class = Class.new(BinData::IO::Transform) do
    def read(count); chain_read(count + 1); end
  end
  options = BinDataSectionTests.string_options(2, lambda { transform_class.new }).merge(:length => 2)
  reader = BinData::Reader.new('ab!', BinData::Context.new({}))
  assert_raise(BinData::TruncatedError) { BinData::Section.new(options).read(reader) }
  assert_equal 0, reader.offset
  assert_equal 'ab!', reader.read(3)
end

assert('sections enforce exact encoded and declared decoded boundaries') do
  options = BinDataSectionTests.string_options(2).merge(:length => 3)
  assert_raise(BinData::TruncatedError) { BinData::Section.new(options).read('abc') }
  assert_raise(BinData::EncodeError) { BinData::Section.new('ab', options).to_binary_s }
  options = BinDataSectionTests.string_options(2).merge(:decoded_length => 3)
  assert_raise(BinData::DecodeError) { BinData::Section.new(options).read('abc') }
  assert_raise(BinData::EncodeError) { BinData::Section.new('ab', options).to_binary_s }
  options[:decoded_length] = 1
  assert_raise(BinData::TruncatedError) { BinData::Section.new(options).read('ab') }
  assert_raise(BinData::EncodeError) { BinData::Section.new('ab', options).to_binary_s }
end

assert('transform adapters reject non-strings oversized chunks and undeclared size changes') do
  [nil, 7, 'abc'].each do |result|
    klass = Class.new(BinData::IO::Transform) { define_method(:read) { |count| result } }
    options = BinDataSectionTests.string_options(2, lambda { klass.new }).merge(:length => 2)
    assert_raise(BinData::DecodeError) { BinData::Section.new(options).read('ab') }
  end
  klass = Class.new(BinData::IO::Transform) do
    def read(count); chain_read(count + 1).byteslice(0, count); end
    def write(bytes); chain_write(bytes + '!'); end
  end
  options = BinDataSectionTests.string_options(2, lambda { klass.new })
  assert_raise(BinData::DecodeError) { BinData::Section.new(options).read('abc') }
  assert_raise(BinData::EncodeError) { BinData::Section.new('ab', options).to_binary_s }
end

assert('only length-preserving sections over bounded seekable inputs expose seeking') do
  options = {:transform => lambda { BinData::Transform::Xor.new(255) }, :type => BinDataSectionTests::Reread, :length => 2}
  assert_equal 'ab', BinData::Section.read_exact("\x9e\x9d".b, options).snapshot
  assert_equal 'ab', BinData::Section.read_exact("\x9e\x9d".b, options, :max_transform_ratio => 1).snapshot
  assert_raise(BinData::LimitError) { BinData::Section.read("\x9e\x9d".b, options, :max_seeks => 0) }
  input = BinDataSectionTests::ForwardInput.new("\x9e\x9d".b)
  assert_raise(BinData::CapabilityError) { BinData::Section.new(options).read(input) }
  options[:transform] = lambda { BinDataSectionTests::Runs.new }
  options[:decoded_length] = 2
  assert_raise(BinData::CapabilityError) { BinData::Section.new(options).read("\x02A".b) }
end

assert('independent encoded decoded and total byte limits preflight transform operations') do
  [:max_transform_encoded_bytes, :max_transform_decoded_bytes].each do |limit|
    transform = BinDataSectionTests::CountedIdentity.new
    options = BinDataSectionTests.string_options(3, lambda { transform })
    input = BinDataSectionTests::ForwardInput.new('abc', 3)
    assert_raise(BinData::LimitError) { BinData::Section.new(options).read(input, limit => 2) }
    assert_equal 0, input.position
    assert_equal(limit == :max_transform_decoded_bytes ? 0 : 1, transform.reads)
    options[:transform] = lambda { BinData::Transform::Identity.new }
    assert_raise(BinData::LimitError) { BinData::Section.new('abc', options).to_binary_s(limit => 2) }
  end
  options = BinDataSectionTests.string_options(3)
  assert_equal 'abc', BinData::Section.new('abc', options).to_binary_s(:max_bytes => 6)
  assert_equal 'abc', BinData::Section.read_exact('abc', options, :max_bytes => 6).snapshot
  assert_raise(BinData::LimitError) { BinData::Section.new('abc', options).to_binary_s(:max_bytes => 5) }
  assert_raise(BinData::LimitError) { BinData::Section.read('abc', options, :max_bytes => 5) }
end

assert('transform expansion bounds are checked before decoding and emitting encoded output') do
  calls = []
  expanding = Class.new(BinDataSectionTests::Runs) do
    define_method(:read) do |count|
      calls << count
      super(count)
    end
  end
  options = {:transform => lambda { expanding.new }, :length => 2,
             :decoded_length => 6, :type => [:string, {:read_length => 6}]}
  input = BinDataSectionTests::ForwardInput.new("\x06A".b)
  assert_raise(BinData::LimitError) { BinData::Section.new(options).read(input, :max_transform_ratio => 2) }
  assert_equal [], calls
  assert_equal 0, input.position
  assert_equal 'AAAAAA', BinData::Section.read_exact("\x06A".b, options, :max_transform_ratio => 3).snapshot
  options = {:transform => lambda { BinDataSectionTests::Runs.new }, :type => [:string, {:read_length => 3}]}
  object = BinData::Section.new('abc', options)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_transform_ratio => 1) }
  assert_equal "\x01a\x01b\x01c".b, object.to_binary_s(:max_transform_ratio => 2)
end

assert('transform work counts callback and chain visits including empty-byte operations') do
  klass = Class.new(BinData::IO::Transform) do
    def before_transform
      10.times { chain_read(0) }
    end
  end
  options = BinDataSectionTests.string_options(1, lambda { klass.new }).merge(:length => 1)
  reader = BinData::Reader.new('a', BinData::Context.new(:max_transform_work => 5))
  assert_raise(BinData::LimitError) { BinData::Section.new(options).read(reader) }
  assert_equal 0, reader.offset
  options = BinDataSectionTests.string_options(1)
  assert_raise(BinData::LimitError) { BinData::Section.new('a', options).to_binary_s(:max_transform_work => 0) }
end

assert('empty sections run lifecycle hooks and require no byte budgets') do
  options = BinDataSectionTests.string_options(0).merge(:length => 0, :decoded_length => 0)
  limits = {:max_bytes => 0, :max_transform_encoded_bytes => 0, :max_transform_decoded_bytes => 0, :max_transform_ratio => 0}
  assert_equal ''.b, BinData::Section.new('', options).to_binary_s(limits)
  assert_equal ''.b, BinData::Section.read_exact('', options, limits).snapshot
  assert_raise(BinData::LimitError) { BinData::Section.new('', options).to_binary_s(limits.merge(:max_transform_work => 1)) }
end

assert('section schema validation rejects invalid factories lengths and XOR keys') do
  assert_raise(BinData::SchemaError) { BinData::Section.new(:type => :uint8) }
  assert_raise(BinData::SchemaError) { BinData::Section.new(:transform => lambda { BinData::Transform::Identity.new }) }
  assert_raise(BinData::SchemaError) { BinData::Section.new(:type => :uint8, :transform => BinData::Transform::Identity.new) }
  options = {:type => :uint8, :transform => lambda { 7 }}
  assert_raise(BinData::SchemaError) { BinData::Section.new(1, options).to_binary_s }
  options[:transform] = lambda { BinData::Transform::Identity.new }
  assert_raise(BinData::SchemaError) { BinData::Section.new(options.merge(:decoded_length => -1)) }
  assert_raise(BinData::SchemaError) { BinData::Section.new(options.merge(:value => 1)) }
  [-1, 256, 'x'].each { |key| assert_raise(ArgumentError) { BinData::Transform::Xor.new(key) } }
  klass = Class.new(BinData::Record) do
    default_parameter :identity_factory => lambda { BinData::Transform::Identity.new }
    section :number, :type => :uint8, :transform => :identity_factory
  end
  assert_equal "\x09".b, klass.new(:number => 9).to_binary_s
end

if Object.const_defined?(:Method) && Object.const_defined?(:UnboundMethod)
  assert('section factories accept bound and unbound methods in their declared scopes') do
    provider = Class.new do
      def factory; BinData::Transform::Xor.new(255); end
    end.new
    options = {:type => :uint8, :transform => provider.method(:factory)}
    assert_equal "\xfe".b, BinData::Section.new(1, options).to_binary_s
    klass = Class.new(BinData::Section) do
      def factory; BinData::Transform::Xor.new(255); end
      default_parameter :transform => instance_method(:factory)
      uint8
    end
    assert_equal "\xfd".b, klass.new(2).to_binary_s
    assert_equal 2, klass.read_exact("\xfd".b).snapshot
  end
end
