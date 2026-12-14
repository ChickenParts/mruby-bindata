module ArrayValueExamples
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

  class ShortOutput
    attr_reader :bytes
    def initialize; @bytes = ''.b; end
    def write(bytes)
      @bytes << bytes.byteslice(0, 1)
      1
    end
  end

  class IndexedEntry < BinData::Record
    uint8 :number, :initial_value => lambda { parent.bias + index }
    virtual :position, :value => lambda { index }
  end

  class Entries < BinData::Array
    mandatory_parameter :bias
    default_parameter :type => IndexedEntry
  end

  class CountedBytes < BinData::Uint8Array
    mandatory_parameter :count
    default_parameter :initial_length => :count
  end

  class Terminated < BinData::Array
    mandatory_parameter :stop
    default_parameter :type => :uint8,
      :read_until => lambda { element == stop && index == array.length - 1 }
  end

  class XorByte < BinData::BasePrimitive
    def read_and_return_value(io); io.readbytes(1).getbyte(0) ^ 0x80; end
    def value_to_binary_string(value); (value ^ 0x80).chr.b; end
    def sensible_default; 0; end
  end
end

assert('standalone arrays share scalar lifecycle and strict fixed serialization') do
  object = BinData::Array.new(:type => :uint16be, :initial_length => 2)
  assert_true object.clear?
  assert_equal [0, 0], object.snapshot
  assert_equal "\0\0\0\0".b, object.to_binary_s
  assert_true object.assign([0x1234, 0x5678]).equal?(object)
  assert_false object.clear?
  assert_equal "\x12\x34\x56\x78".b, object.to_binary_s
  assert_equal 4, object.num_bytes
  object.push(9)
  assert_raise(BinData::EncodeError) { object.to_binary_s }
  object.clear
  assert_true object.clear?
  assert_equal [0, 0], object.snapshot
  flexible = BinData::Array.new([1, 2, 3], :type => :uint8, :initial_length => 1, :strict_length => false)
  assert_equal "\x01\x02\x03".b, flexible.to_binary_s
  assert_equal [4], flexible.read("\x04\x05").snapshot
end

assert('standalone array reads are transactional and share Reader state') do
  parameters = {:type => :uint16be, :initial_length => 2}
  object = BinData::Array.read_exact("\x01\x02\x03\x04", parameters)
  assert_equal [0x0102, 0x0304], object.snapshot
  assert_raise(BinData::TruncatedError) { object.read("\x05\x06\x07") }
  assert_equal [0x0102, 0x0304], object.snapshot
  assert_raise(BinData::DecodeError) { object.read_exact("\0\0\0\0x") }
  context = BinData::Context.new(:max_bytes => 3, :max_total_elements => 2)
  reader = BinData::Reader.new("\x04\x05\x06", context)
  assert_equal [4, 5], BinData::Array.read(reader, :type => :uint8, :initial_length => 2).snapshot
  assert_equal 6, BinData::Uint8.read(reader).snapshot
  assert_equal 3, context.bytes
end

assert('standalone array collection access and mutations are explicit and bounded') do
  object = BinData::Array.new([1, 2], :type => :uint8)
  assert_equal nil, object[10]
  assert_equal nil, object.at(10)
  assert_equal 2, object.at(-1)
  assert_equal 2, object.length
  assert_equal [1, 2], object[0, 2]
  assert_equal [1, 2], object[0..1]
  assert_equal 2, object[-1]
  assert_equal 1, object.first
  assert_equal [1, 2], object.last(2)
  object[4] = 5
  assert_equal [1, 2, 0, 0, 5], object.snapshot
  object.insert(-1, 6).unshift(9).concat([7, 8])
  assert_equal [9, 1, 2, 0, 0, 5, 6, 7, 8], object.snapshot
  assert_equal 9, object.shift
  assert_equal 8, object.pop
  assert_equal 0, object.delete_at(2)
  object.resize(3)
  assert_equal [1, 2, 0], object.snapshot
  assert_equal 1, object.index(2)
  assert_equal 2, object.find_index { |number| number == 0 }
  assert_equal nil, object.index
  assert_equal [2, 3, 1], object.map { |number| number + 1 }
  assert_raise(IndexError) { object[-5] = 4 }
  assert_raise(RangeError) { object.push(256) }
  assert_equal [1, 2, 0], object.snapshot
  assert_raise(BinData::LimitError) { object.resize(BinData::DEFAULT_LIMITS[:max_array_length] + 1) }
  assert_equal [1, 2, 0], object.snapshot
  detached = object.to_ary
  detached << 9
  assert_equal [1, 2, 0], object.snapshot
end

assert('standalone arrays keep custom types and rebind shifted parent and index scopes') do
  object = ArrayValueExamples::Entries.new(:bias => 10, :initial_length => 2, :strict_length => false)
  retained = object[1]
  assert_equal [10, 11], object.map { |entry| entry.number }
  assert_equal [0, 1], object.map { |entry| entry.position }
  object.unshift(:number => 7)
  assert_true object[2].equal?(retained)
  assert_equal 2, retained.index
  assert_equal 2, retained.position
  assert_true retained.parent.parent.equal?(object)
  assert_equal 2, object.find_index_of(retained)
  object[4] = {:number => 20}
  assert_equal [7, 10, 11, 13, 20], object.map { |entry| entry.number }
  assert_equal "\x07\x0a\x0b\x0d\x14".b, object.to_binary_s
  custom = BinData::Array.new([1, 2], :type => ArrayValueExamples::XorByte, :initial_length => 2)
  assert_equal "\x81\x82".b, custom.to_binary_s
  assert_equal [3, 4], custom.read_exact("\x83\x84").snapshot
end

assert('standalone array mutations retain cached Choice alternatives') do
  owner_class = Class.new(BinData::Record) { uint8 :mode }
  owner = owner_class.new(:mode => 1)
  choices = [:choice, {:choices => {1 => :uint8, 2 => :uint16be}, :selection => lambda { parent.mode }}]
  object = BinData::Array.new([7], {:type => choices}, owner)
  retained = object[0]
  owner.mode = 2
  object[0] = 0x1234
  object.unshift(0x5678)
  assert_true object[1].equal?(retained)
  assert_equal [0x5678, 0x1234], object.snapshot
  owner.mode = 1
  assert_equal 7, object[1].snapshot
  owner.mode = 2
  assert_equal 0x1234, object[1].snapshot
  recipient = BinData::Array.new(object, {:type => choices}, owner)
  assert_equal [0x5678, 0x1234], recipient.snapshot
  assert_false recipient.value.equal?(object.value)
end

assert('standalone arrays compose nested arrays bitfields and sentinel modes') do
  nested = BinData::Array.new([[1, 2], [3, 4]], :initial_length => 2,
    :type => [:array, {:type => :uint8, :initial_length => 2}])
  assert_equal "\x01\x02\x03\x04".b, nested.to_binary_s(:max_total_elements => 6, :max_depth => 2)
  assert_raise(BinData::LimitError) { nested.to_binary_s(:max_total_elements => 5) }
  assert_raise(BinData::LimitError) { nested.snapshot_with_context(BinData::Context.new(:max_total_elements => 5)) }
  detached = nested.snapshot
  detached[0][0] = 9
  assert_equal [[1, 2], [3, 4]], nested.snapshot
  packed = BinData::Array.new([1, 2, 3], :type => :bit3, :initial_length => 3)
  assert_equal "\x29\x80".b, packed.to_binary_s
  assert_equal [1, 2, 3], packed.read_exact("\x29\x80").snapshot
  sentinel = BinData::Array.read("\x01\x02\0\xff", :type => :uint8, :read_until => lambda { element == 0 })
  assert_equal [1, 2, 0], sentinel.snapshot
  assert_equal "\x01\x02\0".b, sentinel.to_binary_s
  assert_equal [1, 2], BinData::Array.read_exact("\x01\x02", :type => :uint8, :read_until => :eof).snapshot
end

assert('standalone arrays can be registered and used as reusable field types') do
  klass = Class.new(BinData::Array) do
    mandatory_parameter :count
    default_parameter :type => :uint8, :initial_length => :count
  end
  BinData.register(:array_value_counted, klass)
  record = Class.new(BinData::Record) do
    uint8 :count
    array_value_counted :items, :count => :count
  end
  object = record.new(:count => 2, :items => [3, 4])
  assert_equal "\x02\x03\x04".b, object.to_binary_s
  assert_equal [3, 4], record.read_exact(object.to_binary_s).items
end

assert('parameterized array default termination predicates use the array parameters') do
  klass = Class.new(BinData::Record) do
    uint8 :stop
    field ArrayValueExamples::Terminated, :items, :stop => 3
    uint8 :tail
  end
  bytes = "\x09\x01\x03\x7f".b
  object = klass.read_exact(bytes)
  assert_equal [1, 3], object.items
  assert_equal 0x7f, object.tail
  assert_equal bytes, object.to_binary_s
  assert_equal bytes, klass.new(:stop => 9, :items => [1, 3], :tail => 0x7f).to_binary_s
  standalone = ArrayValueExamples::Terminated.read_exact("\x01\x03", :stop => 3)
  assert_equal [1, 3], standalone.snapshot
  assert_equal "\x01\x03".b, standalone.to_binary_s
end

assert('supplied array termination predicates retain locals in the containing record scope') do
  klass = Class.new(BinData::Record) do
    uint8 :stop
    field ArrayValueExamples::Terminated, :items, :stop => 9,
      :read_until => lambda {
        parent.is_a?(BinData::Record) && element == stop && index == 1 && array == [1, stop]
      }
    uint8 :tail
  end
  bytes = "\x03\x01\x03\x7f".b
  object = klass.read_exact(bytes)
  assert_equal [1, 3], object.items
  assert_equal 0x7f, object.tail
  assert_equal bytes, object.to_binary_s
  assert_equal bytes, klass.new(:stop => 3, :items => [1, 3], :tail => 0x7f).to_binary_s
  assert_raise(BinData::EncodeError) { klass.new(:stop => 3, :items => [1, 9], :tail => 0x7f).to_binary_s }
end

assert('standalone supplied array termination predicates retain the scalar and locals') do
  parameters = {:stop => 3, :read_until => lambda {
    parent.is_a?(ArrayValueExamples::Terminated) && parent.eval_parameter(:stop) == stop &&
      element == stop && index == 1 && array == [1, stop]
  }}
  object = ArrayValueExamples::Terminated.new([1, 3], parameters)
  assert_equal "\x01\x03".b, object.to_binary_s
  assert_equal [1, 3], object.read_exact("\x01\x03").snapshot
  assert_equal [1, 3], ArrayValueExamples::Terminated.read_exact("\x01\x03", parameters).snapshot
  object.assign([1, 9])
  assert_raise(BinData::EncodeError) { object.to_binary_s }
end

assert('Uint8Array shares lifecycle and stores binary data with detached snapshots') do
  object = BinData::Uint8Array.new(:initial_length => 3)
  assert_true object.clear?
  assert_equal [0, 0, 0], object.snapshot
  assert_true object.value.is_a?(BinData::ByteArrayValue)
  assert_true object.value.__bytes.frozen?
  assert_true object.assign([0, 128, 255]).equal?(object)
  assert_equal "\0\x80\xff".b, object.to_binary_s
  assert_equal 3, object.num_bytes
  assert_equal [0, 128, 255], object.to_ary
  detached = object.snapshot
  detached[0] = 99
  binary = object.value.to_binary_s
  binary << 'x'
  assert_equal [0, 128, 255], object.snapshot
  object.clear
  assert_true object.clear?
  assert_equal [0, 0, 0], object.snapshot
  input = "\xc3\xa9\0".b
  object.assign(input)
  input << 'x'
  assert_equal [195, 169, 0], object.snapshot
  assert_equal 3, object.length
end

assert('Uint8Array collection methods keep compact storage and strict writes') do
  object = BinData::Uint8Array.new([1, 2], :initial_length => 2)
  assert_equal nil, object[10]
  assert_equal nil, object.at(10)
  assert_equal 2, object.at(-1)
  assert_equal 2, object.size
  assert_equal [1, 2], object[0..1]
  assert_equal [1, 2], object[0, 2]
  assert_equal [2], object.last(1)
  assert_equal 1, object.first
  object[4] = 5
  assert_equal [1, 2, 0, 0, 5], object.snapshot
  assert_raise(BinData::EncodeError) { object.to_binary_s }
  object.insert(-1, 6).unshift(9).concat("\x07\x08")
  assert_equal [9, 1, 2, 0, 0, 5, 6, 7, 8], object.snapshot
  assert_equal 9, object.shift
  assert_equal 8, object.pop
  assert_equal 0, object.delete_at(2)
  object.resize(2)
  assert_equal [1, 2], object.snapshot
  assert_equal 1, object.index(2)
  assert_equal 0, object.find_index { |number| number == 1 }
  assert_equal nil, object.index
  assert_equal [2, 3], object.map { |number| number + 1 }
  assert_equal "\x01\x02".b, object.to_binary_s
  assert_raise(IndexError) { object[-4] = 4 }
  assert_raise(BinData::LimitError) { object.resize(BinData::DEFAULT_LIMITS[:max_array_length] + 1) }
  assert_equal [1, 2], object.snapshot
end

assert('Uint8Array validates bytes transactionally with explicit overflow policies') do
  object = BinData::Uint8Array.new([3, 4])
  assert_raise(RangeError) { object.assign([1, 256]) }
  assert_raise(RangeError) { object.push(7, -1) }
  assert_raise(TypeError) { object[0] = 1.5 }
  assert_equal [3, 4], object.snapshot
  wrapped = BinData::Uint8Array.new([-1, 256, 257], :overflow => :wrap)
  assert_equal [255, 0, 1], wrapped.snapshot
  wrapped.push(511)
  assert_equal [255, 0, 1, 255], wrapped.snapshot
  wrapped.assign([(1 << 80) + 255, -(1 << 80) - 1])
  assert_equal [255, 255], wrapped.snapshot
  assert_true wrapped.value == [255, 255]
  assert_false wrapped.value == [255, (1 << 80) + 255]
  saturated = BinData::Uint8Array.new([-9, 1, 999], :overflow => :saturate)
  assert_equal [0, 1, 255], saturated.snapshot
  assert_raise(BinData::SchemaError) { BinData::Uint8Array.new(:overflow => :truncate) }
  assert_raise(BinData::SchemaError) { BinData::Uint8Array.new(:read_until => lambda { element == 0 }) }
  assert_raise(BinData::SchemaError) { BinData::Uint8Array.new(:initial_length => 1, :read_until => :eof) }
  assert_raise(BinData::SchemaError) { BinData::Uint8Array.new(:strict_length => false) }
end

assert('Uint8Array reads fixed and EOF modes from bounded and forward streams') do
  object = BinData::Uint8Array.read_exact("\0\x80\xff", :initial_length => 3)
  assert_equal [0, 128, 255], object.snapshot
  assert_raise(BinData::TruncatedError) { object.read("\x01\x02") }
  assert_equal [0, 128, 255], object.snapshot
  source = ArrayValueExamples::ForwardInput.new("\x01\x02\xff")
  assert_equal [1, 2, 255], BinData::Uint8Array.read(source, :read_until => :eof).snapshot
  assert_equal [], BinData::Uint8Array.read_exact('', :read_until => :eof).snapshot
  assert_equal [1, 2], BinData::Uint8Array.read_exact("\x01\x02", {:read_until => :eof}, {:max_bytes => 2, :max_total_elements => 2}).snapshot
  assert_raise(BinData::LimitError) { BinData::Uint8Array.read("\x01\x02", {:read_until => :eof}, {:max_total_elements => 1}) }
  assert_raise(BinData::LimitError) { BinData::Uint8Array.read(source = ArrayValueExamples::ForwardInput.new("\x01\x02"), {:read_until => :eof}, {:max_array_length => 1}) }
  flexible = BinData::Uint8Array.new([1, 2, 3], :initial_length => 1, :strict_length => false)
  assert_equal "\x01\x02\x03".b, flexible.to_binary_s
  assert_equal [9], flexible.read("\x09\x08").snapshot
  assert_equal [], BinData::Uint8Array.read("\x01\x02").snapshot
end

assert('byte-array fields expose a compact mutable proxy and ordinary snapshot arrays') do
  klass = Class.new(BinData::Record) do
    uint8 :count
    uint8_array :data, :initial_length => :count
    uint8 :tail
  end
  object = klass.read_exact("\x03\x01\x02\xff\x07")
  assert_true object.data.is_a?(BinData::ByteArrayValue)
  assert_equal [1, 2, 255], object.data.snapshot
  assert_equal({:count => 3, :data => [1, 2, 255], :tail => 7}, object.snapshot)
  object.data[1] = 9
  assert_equal "\x03\x01\x09\xff\x07".b, object.to_binary_s
  copy = object.copy_with_context(BinData::Context.new({}))
  copy.data[0] = 8
  assert_equal [1, 9, 255], object.data.snapshot
  assert_equal [8, 9, 255], copy.data.snapshot
  assert_raise(BinData::LimitError) { object.snapshot_with_context(BinData::Context.new(:max_total_elements => 2)) }
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_array_length => 2) }
end

assert('byte-array defaults and nested arrays honor cumulative element and depth limits') do
  prototype = BinData::Uint8Array.new([7, 8]).value
  klass = Class.new(BinData::Record) do
    uint8_array :first, :initial_length => 2, :initial_value => prototype
    uint8_array :second, :initial_length => 2, :initial_value => prototype
  end
  object = klass.new
  object.first[0] = 9
  assert_equal [7, 8], object.second.snapshot
  assert_equal [7, 8], prototype.snapshot
  assert_equal "\x09\x08\x07\x08".b, object.to_binary_s(:max_total_elements => 4, :max_depth => 2)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_total_elements => 3) }
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_depth => 1) }
  nested = BinData::Array.new([[1, 2], [3, 4]], :initial_length => 2,
    :type => [:uint8_array, {:initial_length => 2}])
  assert_equal [[1, 2], [3, 4]], nested.snapshot
  assert_equal "\x01\x02\x03\x04".b, nested.to_binary_s(:max_total_elements => 6)
  assert_raise(BinData::LimitError) { nested.to_binary_s(:max_total_elements => 5) }
end

assert('parameterized byte arrays computed values assertions and overflow inherit field context') do
  klass = Class.new(BinData::Record) do
    overflow :wrap
    uint8 :count
    field ArrayValueExamples::CountedBytes, :data, :count => :count
    uint8_array :constant, :initial_length => 2, :value => [3, 4]
  end
  object = klass.new(:count => 2, :data => [256, -1])
  assert_equal "\x02\0\xff\x03\x04".b, object.to_binary_s
  assert_equal [0, 255], klass.read_exact(object.to_binary_s).data.snapshot
  assert_raise(BinData::DecodeError) { klass.read("\x02\0\xff\x03\x05") }
  checked = BinData::Uint8Array.new([1, 2], :initial_length => 2, :assert => [1, 2])
  assert_equal "\x01\x02".b, checked.to_binary_s
  assert_raise(BinData::DecodeError) { checked.read("\x01\x03") }
  computed = BinData::Uint8Array.new(:value => [3, 4])
  assert_raise(ArgumentError) { computed.push(5) }
end

assert('Uint8Array subclass alignment inherits defaults and scopes supplied overrides') do
  base = Class.new(BinData::Uint8Array) do
    default_parameter :initial_length => 2, :spacing => 4, :byte_align => :spacing,
      :pad_byte => 0x66, :verify_padding => true
  end
  child = Class.new(base) { default_parameter :spacing => 3 }
  inner = Class.new(BinData::Record) do
    uint8 :spacing
    field child, :inherited
    field child, :overridden, :spacing => 6,
      :byte_align => :spacing, :pad_byte => lambda { spacing + 0x80 }
    uint8 :tail
  end
  klass = Class.new(BinData::Record) do
    uint8 :prefix
    record :body, :type => inner
  end
  values = {:prefix => 0xaa,
    :body => {:spacing => 4, :inherited => [1, 2], :overridden => [3, 4], :tail => 0x7f}}
  bytes = "\xaa\x04ff\x01\x02\x84\x84\x84\x03\x04\x7f".b
  object = klass.new(values)
  assert_equal bytes, object.to_binary_s
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal 3, object.body.field_offset(:inherited)
  assert_equal 8, object.body.field_offset(:overridden)
  assert_equal 4, object.body.field_offset(:inherited, :absolute => true)
  assert_equal 9, object.body.field_offset(:overridden, :absolute => true)
  bad_default = bytes.dup
  bad_default.setbyte(2, 0)
  assert_raise(BinData::DecodeError) { klass.read_exact(bad_default) }
  bad_override = bytes.dup
  bad_override.setbyte(6, 0)
  assert_raise(BinData::DecodeError) { klass.read_exact(bad_override) }
  assert_equal "\x01\x02".b, base.new([1, 2]).to_binary_s
  assert_equal [1, 2], child.read_exact("\x01\x02").snapshot
end

assert('byte arrays align after packed prefixes and respect enclosing buffer EOF') do
  klass = Class.new(BinData::Record) do
    bit3 :flags
    uint8_array :tail, :read_until => :eof
  end
  assert_equal [], klass.read_exact("\xa0").tail.snapshot
  assert_equal "\xa0".b, klass.new(:flags => 5, :tail => []).to_binary_s
  assert_equal [1, 2], klass.read_exact("\xa0\x01\x02").tail.snapshot
  framed = Class.new(BinData::Record) do
    buffer :body, :type => [:uint8_array, {:read_until => :eof}], :length => 2
    uint8 :tail
  end
  object = framed.read_exact("\x01\x02\x03")
  assert_equal [1, 2], object.body.snapshot
  assert_equal 3, object.tail
  assert_equal "\x01\x02\x03".b, object.to_binary_s
end

assert('standalone arrays and compact byte arrays use checked partial output writes') do
  array = BinData::Array.new([1, 2], :type => :uint8)
  bytes = BinData::Uint8Array.new([3, 4])
  output = ArrayValueExamples::ShortOutput.new
  assert_true array.write(output).equal?(array)
  assert_true bytes.write(output).equal?(bytes)
  assert_equal "\x01\x02\x03\x04".b, output.bytes
  assert_raise(BinData::LimitError) { bytes.to_binary_s(:max_bytes => 1) }
  assert_raise(BinData::LimitError) { bytes.snapshot_with_context(BinData::Context.new(:max_depth => 0)) }
end
