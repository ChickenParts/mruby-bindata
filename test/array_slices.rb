assert('typed array slice assignment supports ranges, insertion, deletion and default gaps') do
  object = BinData::Array.new([1, 2, 3, 4], :type => :uint8)
  object[1, 2] = [8, 9, 10]
  assert_equal [1, 8, 9, 10, 4], object.snapshot
  object[-3..-2] = [7]
  assert_equal [1, 8, 7, 4], object.snapshot
  object[1...1] = [5, 6]
  assert_equal [1, 5, 6, 8, 7, 4], object.snapshot
  object[2..4] = []
  assert_equal [1, 5, 4], object.snapshot
  object[5, 99] = [9]
  assert_equal [1, 5, 4, 0, 0, 9], object.snapshot
  object[1, 1] = 3
  assert_equal "\x01\x03\x04\x00\x00\x09".b, object.to_binary_s
end

assert('typed array count-taking removals preserve order and no-count behavior') do
  object = BinData::Array.new([1, 2, 3, 4, 5], :type => :uint8)
  assert_equal [4, 5], object.pop(2)
  assert_equal [1], object.shift(1)
  assert_equal [], object.pop(0)
  assert_equal [], object.shift(0)
  assert_equal [2, 3], object.snapshot
  assert_equal [2, 3], object.shift(99)
  assert_equal [], object.pop(99)
  assert_equal nil, object.shift
  object.push(8, 9)
  assert_equal 9, object.pop
  assert_equal 8, object.shift
end

assert('typed array slice failures preserve old values and reject invalid coordinates') do
  object = BinData::Array.new([1, 2, 3], :type => :uint8)
  assert_raise(RangeError) { object[1, 1] = [4, 256] }
  assert_equal [1, 2, 3], object.snapshot
  assert_raise(IndexError) { object[-4, 1] = [1] }
  assert_raise(RangeError) { object[-4..1] = [1] }
  assert_raise(ArgumentError) { object[0, -1] = [] }
  assert_raise(TypeError) { object[0.5, 1] = [] }
  assert_raise(ArgumentError) { object.pop(-1) }
  assert_raise(ArgumentError) { object.shift(1, 2) }
  assert_equal [1, 2, 3], object.snapshot
  parent = Class.new(BinData::Record).new
  parent.instance_variable_set(:@active_context, BinData::Context.new(:max_array_length => 4))
  object.__bind(parent)
  assert_raise(BinData::LimitError) { object[8, 0] = [] }
  assert_equal [1, 2, 3], object.snapshot
end

assert('typed array slices copy replacement records and rebind retained children') do
  entry = Class.new(BinData::Record) do
    uint8 :tag, :value => -> { index }
    uint8 :payload
  end
  object = BinData::Array.new([{:payload => 10}, {:payload => 20}], :type => entry)
  retained = object[1]
  source = entry.new(:payload => 99)
  object[0, 1] = [source, {:payload => 30}]
  assert_true object[2].equal?(retained)
  assert_false object[0].equal?(source)
  source.payload = 1
  assert_equal [99, 30, 20], object.snapshot.map { |item| item[:payload] }
  assert_equal "\x00\x63\x01\x1e\x02\x14".b, object.to_binary_s
  removed = object.shift(1)
  assert_equal 99, removed[0].payload
  assert_equal "\x00\x1e\x01\x14".b, object.to_binary_s
end

assert('typed array slices retain cached Choice alternatives across index changes') do
  parent = Class.new(BinData::Record) { uint8 :kind }.new(:kind => 0)
  object = BinData::Array.new([10, 20],
    {:type => [:choice, {:selection => :kind, :choices => {0 => :uint8, 1 => :uint16le}}]}, parent)
  retained = object[1]
  parent.kind = 1
  retained.assign(600)
  parent.kind = 0
  object[0, 0] = [30]
  assert_true retained.equal?(object[2])
  assert_equal [30, 10, 20], object.snapshot
  parent.kind = 1
  assert_equal 600, object[2].snapshot
  object[1, 1] = [retained]
  assert_false object[1].equal?(retained)
  assert_equal 600, object[1].snapshot
  parent.kind = 0
  assert_equal 20, object[1].snapshot
end

assert('compact byte slices accept arrays strings proxies and scalar values') do
  object = BinData::Uint8Array.new([1, 2, 3, 4])
  object[1, 2] = "\x08\x09\x0a".b
  assert_equal [1, 8, 9, 10, 4], object.snapshot
  object[-3..-2] = BinData::Uint8Array.new([7])
  assert_equal [1, 8, 7, 4], object.snapshot
  object[1...1] = [5, 6]
  object[2..4] = []
  object[5, 99] = 9
  assert_equal [1, 5, 4, 0, 0, 9], object.snapshot
  assert_equal "\x01\x05\x04\0\0\x09".b, object.to_binary_s
  assert_equal [0, 9], object.pop(2)
  assert_equal [1, 5], object.shift(2)
  assert_equal [], object.pop(0)
  assert_equal [4, 0], object.shift(99)
  assert_equal [], object.pop(99)
  assert_equal nil, object.pop
end

assert('compact byte slice mutation is atomic and checks limits before allocating gaps') do
  object = BinData::Uint8Array.new([1, 2, 3])
  assert_raise(RangeError) { object[1, 1] = [4, 256] }
  assert_equal [1, 2, 3], object.snapshot
  assert_raise(RangeError) { object[-4..1] = [1] }
  assert_raise(ArgumentError) { object[0, -1] = [] }
  assert_raise(ArgumentError) { object.shift(-1) }
  parent = Class.new(BinData::Record).new
  parent.instance_variable_set(:@active_context, BinData::Context.new(:max_array_length => 4))
  object.__bind(parent)
  assert_raise(BinData::LimitError) { object[8, 0] = [] }
  assert_equal [1, 2, 3], object.snapshot
  wrapped = BinData::Uint8Array.new([1, 2], :overflow => :wrap)
  wrapped[0, 1] = [-1, 256]
  assert_equal [255, 0, 2], wrapped.snapshot
end

assert('slice assignment and count removal honor shared aggregate limits') do
  parent = Class.new(BinData::Record).new
  parent.instance_variable_set(:@active_context, BinData::Context.new(:max_total_elements => 3))
  general = BinData::Array.new([1, 2, 3], :type => :uint8).__bind(parent)
  bytes = BinData::Uint8Array.new([1, 2, 3]).__bind(parent)
  assert_equal [1, 2], general.shift(2)
  assert_equal [1, 2], bytes.shift(2)
  assert_raise(BinData::LimitError) { general[0, 0] = [4, 5, 6] }
  assert_raise(BinData::LimitError) { bytes[0, 0] = [4, 5, 6] }
  assert_equal [3], general.snapshot
  assert_equal [3], bytes.snapshot
end
