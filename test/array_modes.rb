# Array termination behavior shared by CRuby and the supported mruby builds.
module BinDataArrayModesTest
  class ForwardInput
    attr_reader :offset, :requests

    def initialize(bytes, chunk = 1)
      @bytes, @chunk, @offset, @requests = bytes, chunk, 0, []
    end

    def read(count)
      @requests << count
      return nil if @offset >= @bytes.bytesize
      count = @chunk if count > @chunk
      result = @bytes.byteslice(@offset, count)
      @offset += result.bytesize
      result
    end
  end

  class InputError < StandardError; end

  class BrokenInput
    def read(count); raise InputError, 'source failed'; end
  end

  class BadInput
    def read(count); 7; end
  end

  class CountedEntry < BinData::Record
    class << self
      attr_accessor :created
    end
    self.created = 0
    uint8 :number

    def initialize(values = {})
      self.class.created += 1
      super(values)
    end
  end
end

assert('arrays without a read count start empty and accept assigned output') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint8
    uint8 :marker
  end
  first, second = klass.new, klass.new
  assert_equal [], first.items
  first.items << 3
  assert_equal [], second.items
  assert_equal "\x03\x07".b, first.assign(:marker => 7).to_binary_s
  assert_equal({:items => [], :marker => 7}, klass.read_exact("\x07").snapshot)
  assert_raise(BinData::DecodeError) { klass.read_exact("\x03\x07") }
end

assert('fixed arrays keep exact output counts unless resizing is explicitly enabled') do
  strict = Class.new(BinData::Record) do
    array :items, :type => :uint8, :initial_length => 2
  end
  flexible = Class.new(BinData::Record) do
    array :items, :type => :uint8, :initial_length => 2, :strict_length => false
  end
  assert_equal [0, 0], strict.new.items
  assert_equal "\x01\x02".b, strict.new(:items => [1, 2]).to_binary_s
  assert_raise(BinData::EncodeError) { strict.new(:items => [1]).to_binary_s }
  assert_raise(BinData::EncodeError) { strict.new(:items => [1, 2, 3]).to_binary_s }
  assert_equal "\x01\x02\x03".b, flexible.new(:items => [1, 2, 3]).to_binary_s
  assert_equal ''.b, flexible.new(:items => []).to_binary_s
  assert_equal [1, 2], flexible.read("\x01\x02\x03").items
  assert_raise(BinData::TruncatedError) { flexible.read("\x01") }
end

assert('array read modes validate conflicts and unsupported termination values') do
  invalid = [
    {},
    {:type => :uint8, :initial_length => 0, :read_until => :eof},
    {:type => :uint8, :read_until => :unknown},
    {:type => :uint8, :read_until => nil},
    {:type => :uint8, :read_until => true},
    {:type => :uint8, :read_until => 3},
    {:type => :uint8, :strict_length => false},
    {:type => :uint8, :initial_length => 1, :strict_length => nil},
    {:type => :uint8, :initial_length => 1, :strict_length => 0},
    {:type => :uint8, :read_until => :eof, :strict_length => true}
  ]
  invalid.each do |options|
    assert_raise(BinData::SchemaError) { BinData.type(:array, options) }
  end
end

assert('sentinel arrays include the matching element and leave subsequent fields') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint16be, :read_until => lambda { element == 0 }
    uint8 :trailer
  end
  values = {:items => [0x1234, 0x5678, 0], :trailer => 9}
  bytes = "\x12\x34\x56\x78\x00\x00\x09".b
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal bytes, klass.new(values).to_binary_s
  assert_equal [0], klass.read("\x00\x00\x07").items
  assert_raise(BinData::TruncatedError) { klass.read("\x12\x34") }
  assert_raise(BinData::TruncatedError) { klass.read("\x12\x34\x00") }
end

assert('sentinel output requires exactly one terminating final element') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint8, :read_until => lambda { element == 0 }
  end
  [[], [1], [1, 2], [0, 1], [1, 0, 0]].each do |items|
    assert_raise(BinData::EncodeError) { klass.new(:items => items).to_binary_s }
  end
  assert_equal "\x01\x02\x00".b, klass.new(:items => [1, 2, 0]).to_binary_s
end

assert('array predicates see the growing prefix index element and containing fields') do
  observed = []
  predicate = lambda do
    observed << [index, element, array.length, parent.limit, limit]
    array.length == limit
  end
  klass = Class.new(BinData::Record) do
    uint8 :limit
    array :items, :type => :uint8, :read_until => predicate
    uint8 :trailer
  end
  bytes = "\x03\x07\x08\x09\xff".b
  object = klass.read_exact(bytes)
  expected = [[0, 7, 1, 3, 3], [1, 8, 2, 3, 3], [2, 9, 3, 3, 3]]
  assert_equal expected, observed
  observed.clear
  assert_equal bytes, object.to_binary_s
  assert_equal expected, observed
  assert_equal [7, 8, 9], object.items
end

assert('sentinel arrays handle records and variable length strings') do
  entry = Class.new(BinData::Record) do
    uint8 :kind
    stringz :label
  end
  klass = Class.new(BinData::Record) do
    array :entries, :type => entry, :read_until => lambda { element.kind == 0 }
    array :labels, :type => :stringz, :read_until => lambda { element.empty? }
  end
  values = {:entries => [{:kind => 1, :label => 'one'}, {:kind => 0, :label => ''}],
            :labels => ['two', 'three', '']}
  bytes = "\x01one\x00\x00\x00two\x00three\x00\x00".b
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal bytes, klass.new(values).to_binary_s
  assert_raise(BinData::TruncatedError) { klass.read("\x01one\x00\x00") }
end

assert('nested array predicates retain inner and outer indices independently') do
  klass = Class.new(BinData::Record) do
    array :rows, :initial_length => 2,
      :type => [:array, {:type => :uint8,
                        :read_until => lambda { index == parent.index + 1 && element == 0 }}]
  end
  values = [[3, 0], [4, 5, 0]]
  bytes = "\x03\x00\x04\x05\x00".b
  assert_equal values, klass.read_exact(bytes).rows
  assert_equal bytes, klass.new(:rows => values).to_binary_s
end

assert('sentinel element assertions preserve their per-element lazy scope') do
  klass = Class.new(BinData::Record) do
    array :items, :read_until => lambda { index == 2 },
      :type => [:uint8, {:assert => lambda { |value| value == index + 1 }}]
  end
  assert_equal [1, 2, 3], klass.read_exact("\x01\x02\x03").items
  assert_raise(BinData::DecodeError) { klass.read("\x01\x01\x03") }
  assert_raise(BinData::EncodeError) { klass.new(:items => [1, 1, 3]).to_binary_s }
end

assert('EOF arrays read all complete elements and accept an empty source') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint16be, :read_until => :eof
  end
  assert_equal [], klass.new.items
  assert_equal [], klass.read_exact('').items
  assert_equal [0x1234, 0xabcd], klass.read_exact("\x12\x34\xab\xcd").items
  assert_equal "\x12\x34\xab\xcd".b, klass.new(:items => [0x1234, 0xabcd]).to_binary_s
  assert_equal ''.b, klass.new.to_binary_s
  assert_raise(BinData::TruncatedError) { klass.read("\x12") }
  assert_raise(BinData::TruncatedError) { klass.read("\x12\x34\xab") }
end

assert('partial EOF records and strings fail without replacing retained values') do
  entry = Class.new(BinData::Record) do
    uint8 :kind
    uint16be :number
  end
  klass = Class.new(BinData::Record) do
    array :items, :type => entry, :read_until => :eof
  end
  object = klass.new(:items => [{:kind => 9, :number => 7}])
  before = object.snapshot
  assert_raise(BinData::TruncatedError) { object.read("\x01\x00\x02\x03\x00") }
  assert_equal before, object.snapshot
  strings = Class.new(BinData::Record) do
    array :items, :type => :stringz, :read_until => :eof
  end
  assert_equal ['a', 'bc'], strings.read_exact("a\x00bc\x00").items
  assert_raise(BinData::TruncatedError) { strings.read("a\x00bc") }
end

assert('EOF arrays handle fragmented forward streams and propagate partial reads') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint16be, :read_until => :eof
  end
  input = BinDataArrayModesTest::ForwardInput.new("\x12\x34\xab\xcd")
  assert_equal [0x1234, 0xabcd], klass.read(input).items
  assert_equal 4, input.offset
  assert_true input.requests.all? { |count| count == 1 }
  assert_equal [], klass.read(BinDataArrayModesTest::ForwardInput.new('')).items
  partial = BinDataArrayModesTest::ForwardInput.new("\x12\x34\xab")
  assert_raise(BinData::TruncatedError) { klass.read(partial) }
  assert_raise(BinDataArrayModesTest::InputError) { klass.read(BinDataArrayModesTest::BrokenInput.new) }
  assert_raise(BinData::DecodeError) { klass.read(BinDataArrayModesTest::BadInput.new) }
end

assert('EOF bounded regions stop at their own boundary without consuming the trailer') do
  klass = Class.new(BinData::Record) do
    buffer :items, :length => 4,
      :type => [:array, {:type => :uint16be, :read_until => :eof}]
    uint8 :trailer
  end
  values = {:items => [0x1234, 0x5678], :trailer => 9}
  bytes = "\x12\x34\x56\x78\x09".b
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal bytes, klass.new(values).to_binary_s
  partial = Class.new(BinData::Record) do
    buffer :items, :length => 3,
      :type => [:array, {:type => :uint16be, :read_until => :eof}]
  end
  assert_raise(BinData::TruncatedError) { partial.read("\x12\x34\x56") }
end

assert('unbounded array limits are checked before constructing the next element') do
  entry = BinDataArrayModesTest::CountedEntry
  [:eof, lambda { element.number == 0 }].each do |mode|
    klass = Class.new(BinData::Record) do
      array :items, :type => entry, :read_until => mode
    end
    entry.created = 0
    assert_raise(BinData::LimitError) { klass.read("\x01\x02\x00", :max_array_length => 2) }
    assert_equal 2, entry.created
    entry.created = 0
    assert_raise(BinData::LimitError) { klass.read("\x01\x02\x00", :max_total_elements => 2) }
    assert_equal 2, entry.created
    entry.created = 0
    assert_raise(BinData::LimitError) { klass.read("\x01", :max_array_length => 0) }
    assert_equal 0, entry.created
  end
end

assert('nested unbounded arrays share exact cumulative element and depth budgets') do
  klass = Class.new(BinData::Record) do
    array :rows, :read_until => :eof,
      :type => [:array, {:type => :uint8, :read_until => lambda { element == 0 }}]
  end
  bytes = "\x01\x00\x02\x00".b
  values = [[1, 0], [2, 0]]
  limits = {:max_array_length => 2, :max_total_elements => 6}
  assert_equal values, klass.read_exact(bytes, limits).rows
  assert_equal bytes, klass.new(:rows => values).to_binary_s(limits)
  assert_raise(BinData::LimitError) { klass.read(bytes, :max_total_elements => 5) }
  assert_raise(BinData::LimitError) { klass.new(:rows => values).to_binary_s(:max_total_elements => 5) }
  assert_raise(BinData::LimitError) { klass.read(bytes, :max_depth => 2) }
  assert_raise(BinData::LimitError) { klass.new(:rows => values).to_binary_s(:max_depth => 2) }
end

assert('EOF array byte budgets include bounded lookahead without charging it twice') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint8, :read_until => :eof
  end
  assert_equal [1, 2], klass.read_exact("\x01\x02", :max_bytes => 2).items
  source = BinDataArrayModesTest::ForwardInput.new("\x01\x02")
  assert_equal [1, 2], klass.read(source, :max_bytes => 3).items
  assert_raise(BinData::LimitError) { klass.read("\x01\x02", :max_bytes => 1) }
  assert_raise(BinData::LimitError) { klass.new(:items => [1, 2]).to_binary_s(:max_bytes => 1) }
end

assert('EOF arrays reject elements that make no forward bit progress') do
  klass = Class.new(BinData::Record) do
    array :items, :type => [:string, {:length => 0}], :read_until => :eof
  end
  assert_equal [], klass.read_exact('').items
  assert_raise(BinData::DecodeError) { klass.read('x') }
  assert_raise(BinData::EncodeError) { klass.new(:items => ['']).to_binary_s }
  fixed = Class.new(BinData::Record) do
    array :items, :type => [:string, {:length => 0}], :initial_length => 2
  end
  assert_equal ['', ''], fixed.read_exact('').items
  assert_equal ''.b, fixed.new(:items => ['', '']).to_binary_s
end

assert('only an immediately terminating sentinel may consume no input') do
  stopped = Class.new(BinData::Record) do
    array :items, :type => [:string, {:length => 0}], :read_until => lambda { element.empty? }
  end
  assert_equal [''], stopped.read_exact('').items
  assert_equal ''.b, stopped.new(:items => ['']).to_binary_s
  endless = Class.new(BinData::Record) do
    array :items, :type => [:string, {:length => 0}], :read_until => lambda { false }
  end
  assert_raise(BinData::DecodeError) { endless.read('') }
  assert_raise(BinData::EncodeError) { endless.new(:items => ['', '']).to_binary_s }
end

assert('EOF bit arrays use all complete bits including the last buffered byte') do
  bits = Class.new(BinData::Record) do
    array :items, :type => :bit1, :read_until => :eof
  end
  values = [1, 0, 1, 0, 0, 1, 0, 1]
  assert_equal values, bits.read_exact("\xa5").items
  assert_equal "\xa5".b, bits.new(:items => values).to_binary_s
  assert_raise(BinData::EncodeError) { bits.new(:items => [1]).to_binary_s }
  prefixed = Class.new(BinData::Record) do
    bit2 :prefix
    array :items, :type => :bit2, :read_until => :eof
  end
  assert_equal({:prefix => 2, :items => [1, 2, 3]}, prefixed.read_exact("\x9b").snapshot)
  assert_equal "\x9b".b, prefixed.new(:prefix => 2, :items => [1, 2, 3]).to_binary_s
  partial = Class.new(BinData::Record) do
    array :items, :type => :bit3, :read_until => :eof
  end
  assert_raise(BinData::TruncatedError) { partial.read("\xa5") }
  assert_raise(BinData::EncodeError) { partial.new(:items => [1, 2]).to_binary_s }
  complete = [1, 2, 3, 4, 5, 6, 7, 0]
  assert_equal "\x29\xcb\xb8".b, partial.new(:items => complete).to_binary_s
  assert_equal complete, partial.read_exact("\x29\xcb\xb8").items
end

assert('sentinel bit arrays preserve packed continuation and final terminators') do
  klass = Class.new(BinData::Record) do
    bit2 :prefix
    array :items, :type => :bit2, :read_until => lambda { element == 0 }
    bit2 :suffix
  end
  values = {:prefix => 2, :items => [1, 3, 0], :suffix => 2}
  bytes = "\x9c\x80".b
  assert_equal values, klass.read_exact(bytes).snapshot
  assert_equal bytes, klass.new(values).to_binary_s
  assert_raise(BinData::EncodeError) { klass.new(:items => [1, 3]).to_binary_s }
end

assert('sentinel predicates observe normalized integer overflow values') do
  klass = Class.new(BinData::Record) do
    array :items, :type => [:uint8, {:overflow => :wrap}],
      :read_until => lambda { element == 0 }
  end
  object = klass.new(:items => [257, 256])
  assert_equal [1, 0], object.items
  assert_equal "\x01\x00".b, object.to_binary_s
  assert_equal [1, 0], klass.read_exact(object.to_binary_s).items
end

assert('sentinel predicates expose the selected choice value') do
  klass = Class.new(BinData::Record) do
    array :items, :read_until => lambda { element == 0 },
      :type => [:choice, {:selection => lambda { index % 2 },
                         :choices => [:uint8, :uint16be]}]
  end
  bytes = "\x03\x00\x00".b
  assert_equal({:items => [3, 0]}, klass.read_exact(bytes).snapshot)
  assert_equal bytes, klass.new(:items => [3, 0]).to_binary_s
end

assert('unbounded element lengths evaluate their own increasing index') do
  klass = Class.new(BinData::Record) do
    array :items, :read_until => :eof,
      :type => [:string, {:length => lambda { index + 1 }}]
  end
  assert_equal ['a', 'bc', 'def'], klass.read_exact('abcdef').items
  assert_equal 'abcdef'.b, klass.new(:items => ['a', 'bc', 'def']).to_binary_s
  assert_raise(BinData::TruncatedError) { klass.read('abcde') }
end

assert('an explicit bound avoids unknown-stream EOF probe budget headroom') do
  klass = Class.new(BinData::Record) do
    array :items, :type => :uint8, :read_until => :eof
  end
  source = BinDataArrayModesTest::ForwardInput.new("\x01\x02\x03")
  context = BinData::Context.new(:max_bytes => 2, :max_total_elements => 2)
  reader = BinData::Reader.new(source, context, :length => 2)
  assert_equal [1, 2], klass.read(reader).items
  assert_equal 2, context.bytes
  assert_equal 2, source.offset
  assert_equal [], klass.read_exact('', :max_bytes => 0, :max_total_elements => 0).items
end

assert('EOF arrays require an explicit byte boundary after a packed prefix') do
  implicit = Class.new(BinData::Record) do
    bit3 :flags
    array :items, :type => :uint8, :read_until => :eof
  end
  assert_raise(BinData::TruncatedError) { implicit.read("\xa0") }
  assert_raise(BinData::EncodeError) { implicit.new(:flags => 5, :items => []).to_binary_s }
  aligned = Class.new(BinData::Record) do
    bit3 :flags
    array :items, :type => :uint8, :read_until => :eof, :byte_align => 1
  end
  assert_equal({:flags => 5, :items => []}, aligned.read_exact("\xa0").snapshot)
  assert_equal "\xa0".b, aligned.new(:flags => 5, :items => []).to_binary_s
  assert_equal({:flags => 5, :items => [7]}, aligned.read_exact("\xa0\x07").snapshot)
end
