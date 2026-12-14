module ParameterExamples
  class SizedText < BinData::Record
    mandatory_parameter :width
    string :text, :length => :width
  end

  class TextValue < BinData::String
    mandatory_parameter :width
    default_parameter :length => :width
  end

  class IndexedEntry < BinData::Record
    uint8 :number, :initial_value => lambda { parent.bias + index }
    virtual :position, :value => lambda { index }
  end

  class ParentValue < BinData::Record
    default_parameter :adjustment => lambda { parent.bias + 1 }
    uint8 :number, :value => lambda { adjustment }
  end
end

assert('declared record parameters support standalone values and mandatory validation') do
  klass = ParameterExamples::SizedText
  assert_raise(BinData::SchemaError) { klass.new }
  assert_raise(BinData::SchemaError) { klass.new({}, :width => 2, :typo => true) }
  object = klass.new({:text => 'abc'}, :width => 3)
  assert_equal 3, object.eval_parameter(:width)
  assert_equal 'abc'.b, object.to_binary_s
  object.read_exact('def')
  assert_equal 'def'.b, object.text
  assert_raise(BinData::TruncatedError) { object.read_exact('xy') }
  assert_equal 'def'.b, object.text
  assert_equal 'xyz'.b, klass.read_exact('xyz', :width => 3).text
  assert_equal 'ab'.b, klass.read_exact('ab', {:width => 2}, {:max_bytes => 2}).text
  assert_raise(BinData::LimitError) { klass.read('ab', :width => 2, :max_bytes => 1) }
end

assert('nested parameter expressions evaluate in the containing record') do
  klass = Class.new(BinData::Record) do
    uint8 :count
    record :payload, :type => ParameterExamples::SizedText, :width => :count
  end
  object = klass.new(:count => 2, :payload => {:text => 'ab'})
  assert_equal "\x02ab".b, object.to_binary_s
  decoded = klass.read_exact("\x03xyz")
  assert_equal 'xyz'.b, decoded.payload.text
  assert_true decoded.payload.parent.equal?(decoded)
  decoded.count = 2
  assert_equal 2, decoded.payload.eval_parameter(:width)
  assert_raise(BinData::EncodeError) { decoded.to_binary_s }
  decoded.payload.text = 'ok'
  assert_equal "\x02ok".b, decoded.to_binary_s
end

assert('default parameter expressions use the child and supplied expressions use its parent') do
  klass = Class.new(BinData::Record) do
    uint8 :bias
    record :defaulted, :type => ParameterExamples::ParentValue
    record :supplied, :type => ParameterExamples::ParentValue, :adjustment => lambda { bias + 2 }
  end
  object = klass.new(:bias => 7)
  assert_equal "\x07\x08\x09".b, object.to_binary_s
  assert_equal 8, object.defaulted.number
  assert_equal 9, object.supplied.number
  decoded = klass.read_exact("\x07\x08\x09")
  decoded.bias = 10
  assert_equal 11, decoded.defaulted.number
  assert_equal 12, decoded.supplied.number
  assert_raise(BinData::DecodeError) { klass.read("\x07\x08\x0a") }
end

assert('inherited parameter schemas retain defaults and freeze after use') do
  base = Class.new(BinData::Record) do
    optional_parameter :extra
    default_parameter :width => 2
    string :text, :length => :width
  end
  child = Class.new(base) { default_parameter :width => 3 }
  assert_equal 'abc'.b, child.new(:text => 'abc').to_binary_s
  assert_equal 'ab'.b, base.new(:text => 'ab').to_binary_s
  assert_equal nil, child.new.eval_parameter(:extra)
  assert_false child.new.has_parameter?(:extra)
  assert_raise(BinData::SchemaError) { child.default_parameter :width => 4 }
  assert_raise(BinData::SchemaError) { base.optional_parameter :later }
  assert_raise(BinData::SchemaError) { child.new.eval_parameter(:missing) }
end

assert('parameter cycles and missing runtime references fail clearly') do
  cyclic = Class.new(BinData::Record) do
    default_parameter :left => :right, :right => :left
    string :text, :length => :left
  end
  assert_raise(BinData::SchemaError) { cyclic.new(:text => '').to_binary_s }
  missing = Class.new(BinData::Record) { string :text, :length => :unknown_count }
  assert_raise(BinData::SchemaError) { missing.new(:text => '').to_binary_s }
  forward = Class.new(BinData::Record) do
    string :text, :length => :count
    uint8 :count
  end
  assert_raise(BinData::SchemaError) { forward.new }
  assert_raise(BinData::SchemaError) { BinData::String.new(:length => :unknown_count) }
end

assert('parameter symbols can resolve schema helper methods') do
  klass = Class.new(BinData::Record) do
    uint8 :units
    string :text, :length => :byte_count
    def byte_count; units * 2; end
  end
  assert_equal "\x02abcd".b, klass.new(:units => 2, :text => 'abcd').to_binary_s
  assert_equal 'abcd'.b, klass.read_exact("\x02abcd").text
  recursive = Class.new(BinData::Record) do
    string :text, :length => :recursive_count
    def recursive_count; evaluate_parameter(:recursive_count); end
  end
  assert_raise(BinData::SchemaError) { recursive.new(:text => '').to_binary_s }
end

assert('array element scopes preserve independent indices and parent access') do
  klass = Class.new(BinData::Record) do
    uint8 :bias
    array :entries, :type => ParameterExamples::IndexedEntry, :initial_length => 3
  end
  object = klass.new(:bias => 10)
  assert_equal [10, 11, 12], object.entries.map { |entry| entry.number }
  assert_equal [0, 1, 2], object.entries.map { |entry| entry.position }
  assert_equal "\x0a\x0a\x0b\x0c".b, object.to_binary_s
  decoded = klass.read_exact("\x0a\x0a\x0b\x0c")
  assert_equal [0, 1, 2], decoded.entries.map { |entry| entry.index }
  assert_true decoded.entries[2].parent.parent.equal?(decoded)
  assert_equal nil, decoded.index
end

assert('nested array indices and deferred assertions use the correct element scope') do
  klass = Class.new(BinData::Record) do
    array :rows, :initial_length => 2,
      :type => [:array, {:initial_length => 2,
        :type => [:uint8, {:value => lambda { parent.index * 2 + index + 1 }}]}]
  end
  bytes = "\x01\x02\x03\x04".b
  assert_equal bytes, klass.new.to_binary_s
  assert_equal [[1, 2], [3, 4]], klass.read_exact(bytes).rows
  assert_raise(BinData::DecodeError) { klass.read("\x01\x02\x03\x03") }
  asserted = Class.new(BinData::Record) do
    array :numbers, :initial_length => 3,
      :type => [:uint8, {:assert => lambda { |number| number == index + 1 }}]
  end
  assert_equal [1, 2, 3], asserted.read_exact("\x01\x02\x03").numbers
  assert_raise(BinData::DecodeError) { asserted.read("\x01\x01\x03") }
end

assert('declared scalar parameters work standalone and through reusable descriptors') do
  klass = ParameterExamples::TextValue
  assert_raise(BinData::SchemaError) { klass.new }
  assert_equal 'abc'.b, klass.new('abc', :width => 3).to_binary_s
  assert_equal 'xy'.b, klass.read_exact('xy', :width => 2).snapshot
  record = Class.new(BinData::Record) do
    uint8 :count
    field ParameterExamples::TextValue, :text, :width => :count
    array :labels, :initial_length => 2,
      :type => [ParameterExamples::TextValue, {:width => lambda { index + 1 }}]
  end
  bytes = "\x03abczxy".b
  object = record.new(:count => 3, :text => 'abc', :labels => ['z', 'xy'])
  assert_equal bytes, object.to_binary_s
  assert_equal object.snapshot, record.read_exact(bytes).snapshot
end

assert('dynamic bit widths can resolve declared scalar parameters') do
  klass = Class.new(BinData::Bit) do
    mandatory_parameter :width
    default_parameter :nbits => :width, :overflow => :wrap
  end
  value = klass.new(15, :width => 3)
  assert_equal 7, value.snapshot
  assert_equal "\xe0".b, value.to_binary_s
  record = Class.new(BinData::Record) do
    uint8 :count
    field klass, :number, :width => :count
  end
  object = record.new(:count => 3, :number => 15)
  assert_equal "\x03\xe0".b, object.to_binary_s
  object.count = 2
  assert_equal 3, object.number
  assert_equal "\x02\xc0".b, object.to_binary_s
end

assert('parent bindings reject cycles and copies retain parameter configuration') do
  object = ParameterExamples::SizedText.new({:text => 'ab'}, :width => 2)
  assert_raise(BinData::SchemaError) { object.__bind(object) }
  copy = object.copy_with_context(BinData::Context.new({}))
  assert_equal 2, copy.eval_parameter(:width)
  copy.text = 'cd'
  assert_equal 'ab'.b, object.to_binary_s
  assert_equal 'cd'.b, copy.to_binary_s
end

assert('supplied scalar expressions keep their containing scope when class defaults exist') do
  scalar = Class.new(BinData::Bit) { default_parameter :overflow => :wrap }
  inner = Class.new(BinData::Record) do
    uint8 :width
    bit :plain, :nbits => lambda { parent.width }
    field scalar, :wrapped, :nbits => lambda { parent.width }
  end
  outer = Class.new(BinData::Record) do
    uint8 :width
    record :payload, :type => inner
  end
  object = outer.new(:width => 5, :payload => {:width => 3, :plain => 17, :wrapped => 17})
  assert_equal 17, object.payload.plain
  assert_equal 17, object.payload.wrapped
  assert_equal "\x05\x03\x8c\x40".b, object.to_binary_s
  assert_equal object.snapshot, outer.read_exact(object.to_binary_s).snapshot
end

assert('field and parameter collisions are rejected in either declaration order') do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      uint8 :length_in_bytes
      optional_parameter :length_in_bytes
      string :text, :length => :length_in_bytes
    end.new
  end
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      default_parameter :length_in_bytes => 2
      uint8 :length_in_bytes
    end
  end
end

assert('virtual defaults and snapshots detach nested mutable values with bounded copying') do
  template = ['ab', {:items => ['cd']}]
  first = BinData::Virtual.new(:initial_value => template)
  second = BinData::Virtual.new(:initial_value => template)
  first.value[0] << 'x'
  snapshot = first.snapshot
  snapshot[1][:items][0] << 'y'
  snapshot << 'later'
  assert_equal ['ab', {:items => ['cd']}], template
  assert_equal template, second.snapshot
  assert_equal ['abx', {:items => ['cd']}], first.snapshot
  assert_raise(BinData::LimitError) do
    BinData::Virtual.new(:initial_value => [1, 2, 3]).to_binary_s(:max_total_elements => 0)
  end
  klass = Class.new(BinData::Record) do
    virtual :metadata, :initial_value => {:label => 'ab', :items => ['cd']}
  end
  object = klass.new
  snapshot = object.snapshot
  snapshot[:metadata][:label] << 'x'
  snapshot[:metadata][:items][0] << 'y'
  assert_equal({:label => 'ab', :items => ['cd']}, object.metadata)
end
