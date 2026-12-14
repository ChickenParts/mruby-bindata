module CompoundDeclarationExamples
  class Point < BinData::Record
    uint8 :x
    uint8 :y
  end

  class XorByte < BinData::BasePrimitive
    def read_and_return_value(io)
      io.readbytes(1).getbyte(0) ^ 0x80
    end

    def value_to_binary_string(value)
      BinData::Codec.encode_integer(value ^ 0x80, 8, false, :little)
    end

    def sensible_default; 0; end
  end
end

assert('inline structs inherit endian defaults and allow explicit mixed endian fields') do
  klass = Class.new(BinData::Record) do
    endian :big
    uint8 :tag
    struct :header do
      uint16 :major
      uint16le :minor
      struct :position do
        uint8 :x
        uint8 :y
      end
    end
  end
  values = { :tag => 3, :header => { :major => 0x1234, :minor => 0x5678, :position => { :x => 9, :y => 10 } } }
  bytes = "\x03\x12\x34\x78\x56\x09\x0a".b
  assert_equal bytes, klass.new(values).to_binary_s
  object = klass.read_exact(bytes)
  assert_equal values, object.snapshot
  assert_equal 0x1234, object.header.major
  assert_equal 9, object.header.position.x
  assert_raise(BinData::TruncatedError) { klass.read(bytes.byteslice(0, 6)) }
end

assert('inline struct defaults and schema inheritance keep independent nested state') do
  base = Class.new(BinData::Record) do
    struct :coordinates do
      uint8 :x, :initial_value => 4
      uint8 :y
    end
  end
  derived = Class.new(base) { uint8 :tag }
  first, second = derived.new, derived.new
  first.coordinates.x = 8
  assert_equal 4, second.coordinates.x
  assert_equal "\x08\0\0".b, first.to_binary_s
  assert_equal "\x04\0".b, base.new.to_binary_s
  assert_raise(BinData::SchemaError) { base.uint8(:late) }
end

assert('standalone structs construct, assign, read and reuse the descriptor factory') do
  fields = [[:uint8, :tag], [:uint16be, :number]]
  object = BinData::Struct.new({ :tag => 2, :number => 0x1234 }, :fields => fields)
  assert_true object.is_a?(BinData::Struct)
  assert_equal "\x02\x12\x34".b, object.to_binary_s
  assert_equal({ :tag => 2, :number => 0x1234 }, BinData::Struct.read_exact("\x02\x12\x34", :fields => fields).snapshot)
  assert_raise(BinData::DecodeError) { BinData::Struct.read_exact("\x02\x12\x34\0", :fields => fields) }
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_bytes => 2) }
  klass = Class.new(BinData::Record) { field BinData::Struct, :data, :fields => fields }
  assert_equal "\x02\x12\x34".b, klass.new(:data => { :tag => 2, :number => 0x1234 }).to_binary_s
end

assert('standalone struct blocks support direct nested field access') do
  object = BinData::Struct.new do
    uint8 :tag
    struct :payload do
      uint16le :number
    end
  end
  object.tag, object.payload.number = 5, 0x1234
  assert_equal "\x05\x34\x12".b, object.to_binary_s
end

assert('struct schema parameters and mutable declaration arrays are validated and detached') do
  options = { :length => 2 }
  fields = [[:string, :data, options]]
  object = BinData::Struct.new({ :data => 'ab' }, :fields => fields)
  options[:length] = 100
  fields[0][0] = :uint8
  fields << [:uint8, :extra]
  assert_equal 'ab'.b, object.to_binary_s
  assert_raise(BinData::SchemaError) { BinData::Struct.new(:fields => [[:uint8, :a], [:uint8, :a]]) }
  assert_raise(BinData::SchemaError) { BinData::Struct.new(:fields => [[:uint8, :snapshot]]) }
  assert_raise(BinData::SchemaError) { BinData::Struct.new(:fields => [[:uint8, :a, {}, :extra]]) }
  assert_raise(BinData::SchemaError) { BinData::Struct.new(:fields => [], :unknown => true) }
  assert_raise(BinData::SchemaError) { BinData::Struct.new(:fields => []) { uint8 :a } }
end

assert('recursive struct and choice specifications stop at the descriptor depth limit') do
  recursive = [:struct, {}]
  recursive[1][:fields] = [[recursive, :child]]
  assert_raise(BinData::SchemaError) { BinData.type(recursive) }
  alternatives = {}
  alternatives[1] = [:choice, { :selection => 1, :choices => alternatives }]
  assert_raise(BinData::SchemaError) { BinData.type(:choice, :selection => 1, :choices => alternatives) }
end

assert('single declaration array blocks describe scalar elements and multiple declarations describe structs') do
  klass = Class.new(BinData::Record) do
    array :numbers, :initial_length => 2 do
      uint16be
    end
    array :points, :initial_length => 2 do
      uint8 :x
      uint8 :y
    end
  end
  values = { :numbers => [0x1234, 0x5678], :points => [{ :x => 1, :y => 2 }, { :x => 3, :y => 4 }] }
  bytes = "\x12\x34\x56\x78\x01\x02\x03\x04".b
  assert_equal bytes, klass.new(values).to_binary_s
  parsed = klass.read_exact(bytes)
  assert_equal values, parsed.snapshot
  assert_equal 3, parsed.points[1].x
end

assert('buffer declaration blocks preserve exact boundaries for inline structs') do
  klass = Class.new(BinData::Record) do
    buffer :payload, :length => 3 do
      uint8 :tag
      uint16be :number
    end
    uint8 :tail
  end
  bytes = "\x01\x12\x34\x07".b
  assert_equal 0x1234, klass.read_exact(bytes).payload.number
  assert_equal bytes, klass.new(:payload => { :tag => 1, :number => 0x1234 }, :tail => 7).to_binary_s
  assert_raise(BinData::TruncatedError) { klass.read("\x01\x12") }
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { array(:data, :type => :uint8, :initial_length => 1) { uint8 } }
  end
end

assert('choice fields select exact byte layouts and preserve scalar branch caches') do
  klass = Class.new(BinData::Record) do
    uint8 :tag
    choice :payload, :selection => :tag, :choices => { 1 => :uint8, 2 => :uint16be }
  end
  object = klass.new(:tag => 1, :payload => 7)
  assert_equal "\x01\x07".b, object.to_binary_s
  object.tag = 2
  assert_equal 0, object.payload
  object.payload = 0x1234
  assert_equal "\x02\x12\x34".b, object.to_binary_s
  object.tag = 1
  assert_equal 7, object.payload
  object.tag = 2
  assert_equal 0x1234, object.payload
  assert_equal({ :tag => 2, :payload => 0x1234 }, klass.read_exact("\x02\x12\x34").snapshot)
end

assert('unknown and nil choice tags fail before reading any branch data') do
  klass = Class.new(BinData::Record) do
    uint8 :tag
    choice :payload, :selection => :tag, :choices => { 1 => :uint16be }
  end
  assert_raise(IndexError) { klass.new(:tag => 9).payload }
  assert_raise(BinData::DecodeError) { klass.read("\x09\x12\x34") }
  assert_raise(BinData::EncodeError, IndexError) { klass.new(:tag => 9).to_binary_s }
  assert_raise(BinData::TruncatedError) { klass.read("\x01\x12") }
  assert_raise(IndexError) { BinData::Choice.new(:selection => nil, :choices => { :default => :uint8 }).value }
end

assert('choice defaults retain separate values for distinct unmatched tags') do
  selected = 'first'
  choice = BinData::Choice.new(:selection => lambda { selected }, :choices => { 'known' => :uint8, :default => :uint16be })
  choice.assign(0x1234)
  selected = 'second'
  assert_equal 0, choice.snapshot
  choice.assign(0x5678)
  selected = 'first'
  assert_equal 0x1234, choice.snapshot
  assert_equal "\x12\x34".b, choice.to_binary_s
  selected = 'known'
  choice.assign(9)
  assert_equal "\x09".b, choice.to_binary_s
end

assert('copy_on_change copies scalar values when switching wire representations') do
  selected = 1
  choice = BinData::Choice.new(:selection => lambda { selected }, :copy_on_change => true,
                             :choices => { 1 => :uint16be, 2 => :uint16le })
  choice.assign(0x1234)
  selected = 2
  assert_equal 0x1234, choice.value
  assert_equal "\x34\x12".b, choice.to_binary_s
  choice.assign(0x5678)
  selected = 1
  assert_equal 0x5678, choice.value
  assert_equal "\x56\x78".b, choice.to_binary_s
end

assert('copy_on_change applies destination overflow rules and retains the old value after failure') do
  selected = 1
  choice = BinData::Choice.new(:selection => lambda { selected }, :copy_on_change => true,
                             :choices => { 1 => :uint16be, 2 => :uint8, 3 => [:uint8, { :overflow => :wrap }] })
  choice.assign(257)
  selected = 2
  assert_raise(RangeError) { choice.value }
  selected = 1
  assert_equal 257, choice.value
  selected = 3
  assert_equal 1, choice.value
end

assert('compound choice blocks retain independently mutable branch records') do
  klass = Class.new(BinData::Record) do
    uint8 :tag
    choice :payload, :selection => :tag do
      struct 1 do
        uint8 :x
        uint8 :y
      end
      struct 2 do
        uint16be :x
        uint16le :y
      end
    end
  end
  object = klass.new(:tag => 1, :payload => { :x => 3, :y => 4 })
  object.payload.x = 5
  object.tag = 2
  object.payload.x, object.payload.y = 0x1234, 0x5678
  assert_equal "\x02\x12\x34\x78\x56".b, object.to_binary_s
  object.tag = 1
  assert_equal({ :x => 5, :y => 4 }, object.payload.snapshot)
  assert_equal({ :tag => 1, :payload => { :x => 5, :y => 4 } }, object.snapshot)
end

assert('copy_on_change converts compound snapshots into distinct destination records') do
  first = Class.new(BinData::Record) { string :data, :length => 2 }
  second = Class.new(BinData::Record) { string :data, :length => 2 }
  selected = 1
  choice = BinData::Choice.new(:selection => lambda { selected }, :copy_on_change => true,
                             :choices => { 1 => first, 2 => second })
  choice.assign(:data => 'ab')
  previous = choice.value
  selected = 2
  assert_true choice.value.is_a?(second)
  assert_equal({ :data => 'ab'.b }, choice.snapshot)
  choice.value.data.setbyte(0, 99)
  assert_equal 'ab'.b, previous.data
  assert_equal 'cb'.b, choice.to_binary_s
end

assert('choices support reusable record and custom primitive branch descriptors') do
  klass = Class.new(BinData::Record) do
    uint8 :tag
    choice :payload, :selection => :tag,
                     :choices => { 1 => CompoundDeclarationExamples::Point, 2 => CompoundDeclarationExamples::XorByte }
  end
  assert_equal "\x01\x03\x04".b, klass.new(:tag => 1, :payload => { :x => 3, :y => 4 }).to_binary_s
  assert_equal 5, klass.read_exact("\x02\x85").payload
  assert_equal "\x02\x85".b, klass.new(:tag => 2, :payload => 5).to_binary_s
  standalone = BinData::Choice.new({ :x => 3, :y => 4 },
                                   :selection => 1, :choices => { 1 => CompoundDeclarationExamples::Point })
  assert_equal "\x03\x04".b, standalone.to_binary_s
end

assert('choice arrays evaluate selection in each element scope and detach snapshots') do
  klass = Class.new(BinData::Record) do
    array :items, :initial_length => 2, :type => [:choice, {
      :selection => lambda { index }, :choices => { 0 => :uint8, 1 => :uint16be }
    }]
  end
  object = klass.new(:items => [7, 0x1234])
  assert_equal "\x07\x12\x34".b, object.to_binary_s
  assert_equal({ :items => [7, 0x1234] }, object.snapshot)
  assert_equal [7, 0x1234], klass.read_exact("\x07\x12\x34").snapshot[:items]
  object.items[0].assign(8)
  assert_equal "\x08\x12\x34".b, object.to_binary_s
end

assert('sparse choice arrays and unnamed choice declarations use numeric indices') do
  object = BinData::Choice.new(:selection => 2, :choices => [nil, :uint8, :uint16be])
  object.assign(0x1234)
  assert_equal "\x12\x34".b, object.to_binary_s
  assert_raise(IndexError) { BinData::Choice.new(:selection => 0, :choices => [nil, :uint8]).value }
  klass = Class.new(BinData::Record) do
    uint8 :tag
    choice :payload, :selection => :tag do
      uint8
      uint16be
    end
  end
  assert_equal "\x01\x12\x34".b, klass.new(:tag => 1, :payload => 0x1234).to_binary_s
end

assert('choice schema validation rejects invalid keys, duplicate keys and conflicting declarations') do
  assert_raise(BinData::SchemaError) { BinData::Choice.new(:choices => { 1 => :uint8 }) }
  assert_raise(BinData::SchemaError) { BinData::Choice.new(:selection => 1, :choices => { nil => :uint8 }) }
  assert_raise(BinData::SchemaError) { BinData::Choice.new(:selection => 1, :choices => { :invalid => :uint8 }) }
  assert_raise(BinData::SchemaError) { BinData::Choice.new(:selection => 1, :choices => { 1 => :uint8 }, :copy_on_change => 1) }
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { choice(:payload, :selection => 1) { uint8 1; uint16be 1 } }
  end
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) { choice(:payload, :selection => 1) { uint8; uint16be 1 } }
  end
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      choice :payload, :selection => :tag, :choices => { 1 => :uint8 }
      uint8 :tag
    end.new
  end
end

assert('reusable choice classes inherit declaration alternatives and default selection parameters') do
  base = Class.new(BinData::Choice) do
    default_parameter :selection => 1
    uint8 1
  end
  child = Class.new(base) do
    uint16be 2
  end
  assert_equal "\x07".b, base.new(7).to_binary_s
  assert_equal "\x12\x34".b, child.new(0x1234, :selection => 2).to_binary_s
  assert_equal 9, child.read_exact("\x09").snapshot
  klass = Class.new(BinData::Record) { field child, :payload, :selection => 2 }
  assert_equal "\x12\x34".b, klass.new(:payload => 0x1234).to_binary_s
  assert_raise(BinData::SchemaError) { child.uint8(3) }
  assert_raise(BinData::SchemaError) { base.uint8(4) }
end

assert('choice subclass parameters resolve in the choice scope and through parent bindings') do
  kind = Class.new(BinData::Choice) do
    mandatory_parameter :encoding
    default_parameter :selection => lambda { eval_parameter(:encoding) }
    uint8 0
    uint16be 1
  end
  object = kind.new(0x1234, :encoding => 1)
  assert_equal 1, object.selection
  assert_equal "\x12\x34".b, object.to_binary_s
  klass = Class.new(BinData::Record) do
    uint8 :tag
    field kind, :payload, :encoding => :tag
  end
  assert_equal "\x01\x12\x34".b, klass.new(:tag => 1, :payload => 0x1234).to_binary_s
  assert_equal 7, klass.read_exact("\0\x07").payload
  assert_raise(BinData::SchemaError) { kind.new }
end

assert('copying records detaches choice caches and remembers the active copied branch') do
  klass = Class.new(BinData::Record) do
    uint8 :tag
    choice :payload, :selection => :tag, :copy_on_change => true,
                     :choices => { 1 => [:string, { :length => 2 }], 2 => [:string, { :length => 2 }] }
  end
  original = klass.new(:tag => 1, :payload => 'ab')
  original.tag = 2
  original.payload
  original.payload = 'cd'
  original.tag = 1
  original.payload
  original.payload = 'ef'
  copy = original.copy_with_context(BinData::Context.new({}))
  copy.tag = 2
  assert_equal 'ef'.b, copy.payload
  copy.payload.setbyte(0, 122)
  assert_equal 'ef'.b, original.payload
  assert_equal 'zf'.b, copy.payload
end

assert('choice alternatives preserve packed bit cursors across compound boundaries') do
  klass = Class.new(BinData::Record) do
    bit2 :tag
    choice :payload, :selection => :tag, :choices => { 1 => :bit3, 2 => :bit6 }
    bit3 :tail
  end
  assert_equal "\x6b".b, klass.new(:tag => 1, :payload => 5, :tail => 3).to_binary_s
  assert_equal({ :tag => 1, :payload => 5, :tail => 3 }, klass.read_exact("\x6b").snapshot)
end

assert('choice keys compare exact wide integers and schema string keys are detached') do
  large = 1 << 64
  descriptor = BinData.type(:choice, :selection => large, :choices => { 0 => :uint8, large => :uint16be })
  klass = Class.new(BinData::Record) { field descriptor, :payload }
  assert_equal "\x12\x34".b, klass.new(:payload => 0x1234).to_binary_s
  key = 'key'
  choice = BinData::Choice.new(:selection => 'key', :choices => { key => :uint8 })
  key << 'changed'
  choice.assign(9)
  assert_equal "\x09".b, choice.to_binary_s
end

assert('choice branch assertions and computed values validate decoded bytes') do
  checked = Class.new(BinData::Record) do
    choice :payload, :selection => 1, :choices => { 1 => [:uint8, { :assert => 7 }] }
  end
  assert_equal 7, checked.read_exact("\x07").payload
  assert_raise(BinData::DecodeError) { checked.read("\x08") }
  assert_raise(BinData::EncodeError) { checked.new(:payload => 8).to_binary_s }
  computed = Class.new(BinData::Record) do
    choice :payload, :selection => 1, :choices => { 1 => [:uint8, { :value => 7 }] }
  end
  assert_equal "\x07".b, computed.new.to_binary_s
  assert_raise(BinData::DecodeError) { computed.read("\x08") }
  assert_raise(ArgumentError) { computed.new(:payload => 9) }
end

assert('choice byte and nesting budgets remain shared with enclosing records') do
  klass = Class.new(BinData::Record) do
    choice :payload, :selection => 1, :choices => { 1 => CompoundDeclarationExamples::Point }
  end
  object = klass.new(:payload => { :x => 3, :y => 4 })
  assert_equal "\x03\x04".b, object.to_binary_s(:max_bytes => 2)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_bytes => 1) }
  assert_raise(BinData::LimitError) { klass.read("\x03\x04", :max_bytes => 1) }
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_depth => 2) }
end

assert('virtual fields derive values and enforce assertions without occupying wire bytes') do
  klass = Class.new(BinData::Record) do
    uint8 :left
    uint8 :right
    virtual :total, :value => lambda { left + right }
    virtual :ordered, :assert => lambda { |_value| left <= right }
  end
  object = klass.read_exact("\x03\x04")
  assert_equal 7, object.total
  assert_equal nil, object.ordered
  assert_equal 2, object.num_bytes
  assert_equal({ :left => 3, :right => 4, :total => 7, :ordered => nil }, object.snapshot)
  assert_raise(BinData::DecodeError) { klass.read("\x05\x04") }
  assert_raise(BinData::EncodeError) { klass.new(:left => 5, :right => 4).to_binary_s }
  assert_raise(ArgumentError) { object.total = 9 }
  assert_equal ''.b, BinData::Virtual.new(:value => 7).to_binary_s
  assert_equal 7, BinData::Virtual.new(:value => 7).snapshot
end

assert('hidden, unnamed and conditional fields compose with inline structs and choices') do
  klass = Class.new(BinData::Record) do
    uint8 :tag
    struct :payload, :hide => [:reserved] do
      uint8 :reserved, :initial_value => 7
      uint8 :number
      uint8 nil, :initial_value => 9
    end
    choice :extra, :onlyif => lambda { tag == 1 }, :selection => 1, :choices => { 1 => :uint8 }
    virtual :internal, :initial_value => 11, :hide => true
  end
  object = klass.new(:tag => 0, :payload => { :number => 3 })
  assert_equal "\0\x07\x03\x09".b, object.to_binary_s
  assert_equal({ :tag => 0, :payload => { :number => 3 } }, object.snapshot)
  assert_equal 7, object.payload.reserved
  object.tag, object.extra = 1, 5
  assert_equal "\x01\x07\x03\x09\x05".b, object.to_binary_s
  assert_equal 5, klass.read_exact(object.to_binary_s).extra
end
