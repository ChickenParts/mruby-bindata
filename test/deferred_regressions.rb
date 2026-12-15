# Independent review cases for deferred lifecycle, structural budgets and
# read-only computed children. Literal wires are unrelated to the serializers.
assert('standalone delayed delegation does not recurse through its wrapper parent') do
  object = BinData::DelayedIO.new('abc', :type => :rest, :read_abs_offset => 0)
  assert_equal 3, object.bytesize
  assert_true object.respond_to?(:bytesize)
  assert_false object.respond_to?(:nonexistent_delayed_method)
  assert_raise(NoMethodError) { object.nonexistent_delayed_method }
  assert_equal 'bc'.b, object[1, 2]
end

assert('parameterized delayed classes preserve forward offset references') do
  delayed = Class.new(BinData::DelayedIO) { default_parameter :type => :uint8 }
  record = Class.new(BinData::Record) do
    auto_call_delayed_io
    field delayed, :payload, :read_abs_offset => :pointer
    uint8 :pointer
  end
  object = record.read_exact("\x02\0\x07".b)
  assert_equal 7, object.payload.snapshot
  assert_equal 2, object.pointer
  assert_equal "\x02\0\x07".b, object.to_binary_s
end

assert('delayed recursive records retain structural depth across automatic passes') do
  node = Class.new(BinData::Record)
  node.uint8 :next_offset
  node.delayed_io :child, :type => node, :read_abs_offset => :next_offset,
    :onlyif => lambda { next_offset != 0 }
  node.auto_call_delayed_io
  wire = "\x01\x02\x03\0".b
  assert_raise(BinData::LimitError) { node.read_exact(wire, :max_depth => 2) }
  object = node.read_exact(wire, :max_depth => 4)
  assert_equal 1, object.next_offset
  assert_equal 2, object.child.value.next_offset
  assert_equal 3, object.child.value.child.value.next_offset
  assert_equal 0, object.child.value.child.value.child.value.next_offset
end

assert('delayed recursive records retain structural depth during explicit passes') do
  node = Class.new(BinData::Record)
  node.uint8 :next_offset
  node.delayed_io :child, :type => node, :read_abs_offset => :next_offset,
    :onlyif => lambda { next_offset != 0 }
  object = node.read("\x01\x02\x03\0".b, :max_depth => 2)
  object.child.read_now!
  assert_equal 2, object.child.value.next_offset
  assert_raise(BinData::LimitError) { object.child.value.child.read_now! }
  assert_equal 2, object.child.value.next_offset
end

assert('cached scalar and record getters do not recharge decoded element budgets') do
  wire = "\x01\x02".b
  typed = BinData::Array.new(:type => :uint8, :initial_length => 2)
  typed.read_exact(wire, :max_total_elements => 2) do |object|
    assert_equal 2, object.value.length
    assert_equal 1, object[0]
  end
  record = Class.new(BinData::Record) { array :items, :type => :uint8, :initial_length => 2 }
  record.new.read_exact(wire, :max_total_elements => 2) do |object|
    assert_equal 2, object.items.length
    assert_equal 2, object.items[1]
  end
end

assert('delayed array assertions validate cached values at an exact element budget') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    delayed_io :items, :read_abs_offset => 0,
      :type => [:array, {:type => :uint8, :initial_length => 2}],
      :assert => lambda { |items| items.length == 2 }
  end
  object = klass.read_exact("\x01\x02".b, :max_total_elements => 2)
  assert_equal [1, 2], object.items.snapshot
  assert_raise(BinData::LimitError) { klass.read_exact("\x01\x02".b, :max_total_elements => 1) }
end

assert('delayed computed children recompute remain read-only and validate received bytes') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :seed
    delayed_io :item, :read_abs_offset => 1,
      :type => [:uint8, {:value => lambda { seed }}]
  end
  object = klass.new(:seed => 7)
  assert_equal 7, object.item.snapshot
  object.seed = 8
  assert_equal 8, object.item.snapshot
  assert_raise(ArgumentError) { object.item.assign(9) }
  assert_raise(ArgumentError) { object.item = 9 }
  assert_equal "\x08\x08".b, object.to_binary_s
  object.read_exact("\x03\x03".b)
  assert_equal 3, object.item.snapshot
  assert_raise(BinData::DecodeError) { object.read_exact("\x04\x05".b) }
  assert_equal 3, object.seed
  assert_equal 3, object.item.snapshot
  copy = object.copy_with_context(BinData::Context.new({}))
  copy.seed = 6
  assert_equal 6, copy.item.snapshot
  assert_equal 3, object.item.snapshot
  assert_equal 0, object.new.item.snapshot
  assert_raise(BinData::SchemaError) do
    BinData::DelayedIO.new(:read_abs_offset => 0, :initial_value => 2,
      :type => [:uint8, {:value => 1}])
  end
end

assert('direct writer detects an inconsistent position before another partial write') do
  stream = Class.new do
    attr_reader :pos, :calls
    def initialize; @pos = @calls = 0; end
    def write(bytes)
      @calls += 1
      @pos += 2
      1
    end
  end.new
  writer = BinData::Writer.new(stream, BinData::Context.new({}))
  assert_raise(BinData::CursorError, BinData::EncodeError) { writer.write('abc') }
  assert_equal 1, stream.calls
  assert_raise(BinData::CursorError) { writer.write('x') }
end
