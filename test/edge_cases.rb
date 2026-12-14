# Regressions found while reviewing schema inheritance and resource budgets.
class EdgeInitialCycle < BinData::Record
  uint8 :marker, :initial_value => lambda { marker }
end

class EdgeDefaultCycle < BinData::Record
  array :items, :type => :uint8, :initial_length => lambda { items.length }
end

class EdgeParent < BinData::Record
  uint8 :first
end

class EdgeChild < EdgeParent
  uint8 :second
end

class EdgeCounted < BinData::Record
  class << self
    attr_accessor :created
  end
  self.created = 0

  def initialize(values = {})
    self.class.created += 1
    super(values)
  end
end

class EdgeDefaultArray < BinData::Record
  array :items, :type => EdgeCounted, :initial_length => 1000
end

class EdgeComputedArray < BinData::Record
  array :items, :type => :uint8, :initial_length => 65_537
end

class EdgeSnapshotChild < BinData::Record
  string :text, :length => 2
end

class EdgeSnapshot < BinData::Record
  string :raw, :length => 2
  stringz :label
  record :child, :type => EdgeSnapshotChild
  array :items, :type => EdgeSnapshotChild, :initial_length => 1
end

assert('initial value cycles raise SchemaError without exhausting the Ruby stack') do
  object = EdgeInitialCycle.new
  assert_raise(BinData::SchemaError) { object.marker }
  object.marker = 7
  assert_equal 7, object.marker
  assert_equal "\x07".b, object.to_binary_s
end

assert('array default length cycles raise SchemaError') do
  assert_raise(BinData::SchemaError) { EdgeDefaultCycle.new.items }
end

assert('a used child schema cannot gain inherited getters for unserialized fields') do
  object = EdgeChild.new(:first => 1, :second => 2)
  assert_raise(BinData::SchemaError) { EdgeParent.uint8 :third }
  assert_equal({:first => 1, :second => 2}, object.snapshot)
  assert_equal "\x01\x02".b, object.to_binary_s
end

assert('compound computed values are rejected instead of failing their own round trip') do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      record :child, :type => EdgeSnapshotChild, :value => {:text => 'ok'}
    end
  end
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      array :items, :type => EdgeSnapshotChild, :initial_length => 1,
                    :value => [{:text => 'ok'}]
    end
  end
end

assert('compound initial values remain supported') do
  klass = Class.new(BinData::Record) do
    record :child, :type => EdgeSnapshotChild, :initial_value => {:text => 'ab'}
    array :items, :type => EdgeSnapshotChild, :initial_length => 1,
                  :initial_value => [{:text => 'cd'}]
  end
  object = klass.new
  assert_equal 'abcd'.b, object.to_binary_s
  assert_equal({:child => {:text => 'ab'.b}, :items => [{:text => 'cd'.b}]}, klass.read('abcd').snapshot)
end

assert('encoding checks caller array limits before allocating lazy default records') do
  EdgeCounted.created = 0
  assert_raise(BinData::LimitError) { EdgeDefaultArray.new.to_binary_s(:max_array_length => 0) }
  assert_equal 0, EdgeCounted.created
end

assert('encoding checks the total element budget before allocating defaults') do
  EdgeCounted.created = 0
  assert_raise(BinData::LimitError) { EdgeDefaultArray.new.to_binary_s(:max_total_elements => 0) }
  assert_equal 0, EdgeCounted.created
end

assert('explicitly supplied arrays may use a deliberately raised operation budget') do
  values = [0] * 65_537
  object = EdgeComputedArray.new(:items => values)
  assert_raise(BinData::LimitError) { object.to_binary_s }
  bytes = object.to_binary_s(:max_array_length => 65_537)
  assert_equal 65_537, bytes.bytesize
  assert_equal 0, bytes.getbyte(65_536)
end

assert('snapshots own their scalar and nested strings') do
  object = EdgeSnapshot.new(:raw => 'ab', :label => 'gh',
                            :child => {:text => 'cd'}, :items => [{:text => 'ef'}])
  snapshot = object.snapshot
  snapshot[:raw] << 'x'
  snapshot[:label] << 'x'
  snapshot[:child][:text] << 'x'
  snapshot[:items][0][:text] << 'x'
  assert_equal 'ab'.b, object.raw
  assert_equal 'gh'.b, object.label
  assert_equal 'cd'.b, object.child.text
  assert_equal 'ef'.b, object.items[0].text
  assert_equal "abgh\x00cdef".b, object.to_binary_s
end

assert('record and array defaults do not share materialized nested records') do
  child = EdgeSnapshotChild.new(:text => 'ok')
  klass = Class.new(BinData::Record) do
    record :child, :type => EdgeSnapshotChild, :initial_value => child
    array :items, :type => EdgeSnapshotChild, :initial_length => 1,
                  :initial_value => [child]
  end
  first = klass.new
  second = klass.new
  first.child.text = 'ab'
  first.items[0].text = 'cd'
  assert_equal 'okok'.b, second.to_binary_s
  assert_equal 'ok'.b, child.text
end

assert('copying a decoded record default leaves computed fields computed') do
  header_class = Class.new(BinData::Record) do
    uint8 :count, :value => lambda { text.bytesize }
    string :text, :read_length => :count
  end
  header = header_class.read_exact("\x02ok")
  klass = Class.new(BinData::Record) do
    record :header, :type => header_class, :initial_value => header
  end
  assert_equal "\x02ok".b, klass.new.to_binary_s
end
