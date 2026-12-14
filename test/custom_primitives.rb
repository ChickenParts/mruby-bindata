module CustomPrimitiveExamples
  # The fixtures below are literals from the unsigned base-128 representation;
  # their expected bytes are independent of the codec under test.
  class VarUInt < BinData::BasePrimitive
    default_parameter :max_octets => 10

    private

    def sensible_default; 0; end

    def read_and_return_value(io)
      result, shift, count = 0, 0, 0
      loop do
        byte = io.readbytes(1).getbyte(0)
        result |= (byte & 127) << shift
        count += 1
        return result if byte < 128
        raise BinData::DecodeError, 'varint is too long' if count >= eval_parameter(:max_octets)
        shift += 7
      end
    end

    def value_to_binary_string(value)
      raise TypeError, 'varint requires a nonnegative Integer' unless value.is_a?(::Integer) && value >= 0
      bytes = ''.b
      loop do
        byte = value & 127
        value >>= 7
        byte |= 128 if value > 0
        bytes << byte.chr
        raise BinData::EncodeError, 'varint is too long' if bytes.bytesize > eval_parameter(:max_octets)
        return bytes unless value > 0
      end
    end
  end

  class FixedPoint < BinData::Primitive
    default_parameter :scale => 100
    int16le :encoded

    private

    def get; encoded.to_f / eval_parameter(:scale); end
    def set(value); self.encoded = (value * eval_parameter(:scale)).round; end
  end

  class PascalString < BinData::Primitive
    uint8 :byte_count, :value => -> { data.bytesize }
    string :data, :read_length => :byte_count

    private

    def get; data; end
    def set(value); self.data = value; end
  end

  class SizedText < BinData::BasePrimitive
    mandatory_parameter :width
    optional_parameter :tag

    private

    def sensible_default; ''.b; end
    def read_and_return_value(io); io.readbytes(eval_parameter(:width)); end
    def value_to_binary_string(value)
      raise TypeError, 'text requires a String' unless value.is_a?(::String)
      raise BinData::EncodeError, 'text width mismatch' unless value.bytesize == eval_parameter(:width)
      value
    end
  end

  class SizedPrimitive < BinData::Primitive
    mandatory_parameter :width
    string :data, :length => :width
    private
    def get; data; end
    def set(value); self.data = value; end
  end

  class Tail < BinData::BasePrimitive
    private
    def sensible_default; ''.b; end
    def read_and_return_value(io); io.read_all_bytes; end
    def value_to_binary_string(value); value; end
  end

  class Reread < BinData::BasePrimitive
    private
    def sensible_default; ''.b; end
    def read_and_return_value(io)
      io.readbytes(2)
      io.seek_to_abs_offset(0)
      io.readbytes(2)
    end
    def value_to_binary_string(value); value; end
  end

  class ShortInput
    attr_reader :calls
    def initialize(bytes); @bytes, @offset, @calls = bytes, 0, 0; end
    def read(count)
      @calls += 1
      result = @bytes.byteslice(@offset, count > 1 ? 1 : count)
      @offset += result.bytesize if result
      result
    end
  end
end

assert('custom primitive compound defaults are detached and respect copy budgets') do
  klass = Class.new(BinData::BasePrimitive) do
    def sensible_default; []; end
    def read_and_return_value(io); []; end
    def value_to_binary_string(value); ''.b; end
  end
  template = {:items => [[1]]}
  first = klass.new(:initial_value => template)
  second = klass.new(:initial_value => template)
  first.value[:items][0] << 2
  assert_equal({:items => [[1]]}, template)
  assert_equal template, second.value
  assert_equal({:items => [[1, 2]]}, first.value)
  detached = first.snapshot
  detached[:items][0] << 3
  assert_equal({:items => [[1, 2]]}, first.value)
  assert_raise(BinData::LimitError) do
    klass.new(:initial_value => [1, 2, 3]).to_binary_s(:max_total_elements => 0)
  end
end

assert('custom primitive default and supplied conditions use their respective scopes') do
  primitive = Class.new(BinData::BasePrimitive) do
    default_parameter :enabled => true, :onlyif => lambda { eval_parameter(:enabled) }
    def sensible_default; 65; end
    def read_and_return_value(io); io.readbytes(1).getbyte(0); end
    def value_to_binary_string(value); value.chr; end
  end
  klass = Class.new(BinData::Record) do
    default_parameter :enabled => false
    field primitive, :defaulted
    field primitive, :supplied, :onlyif => lambda { eval_parameter(:enabled) }
  end
  assert_equal 'A'.b, klass.new.to_binary_s
  assert_equal({:defaulted => 65}, klass.read_exact('A').snapshot)
  assert_equal 'AA'.b, klass.new({}, :enabled => true).to_binary_s
  no_outer_parameter = Class.new(BinData::Record) { field primitive, :number }
  assert_equal 'A'.b, no_outer_parameter.new.to_binary_s
end

assert('custom BasePrimitive decodes and encodes independent unsigned varint fixtures') do
  fixtures = [
    [0, "\x00"], [1, "\x01"], [127, "\x7f"],
    [128, "\x80\x01"], [300, "\xac\x02"],
    [624485, "\xe5\x8e\x26"],
    [4294967296, "\x80\x80\x80\x80\x10"]
  ]
  fixtures.each do |fixture|
    number, bytes = fixture
    object = CustomPrimitiveExamples::VarUInt.new(number)
    assert_equal bytes.b, object.to_binary_s
    assert_equal bytes.bytesize, object.num_bytes
    assert_equal number, CustomPrimitiveExamples::VarUInt.read_exact(bytes).value
  end
  assert_raise(BinData::TruncatedError) { CustomPrimitiveExamples::VarUInt.read("\x80") }
  assert_raise(BinData::DecodeError) do
    CustomPrimitiveExamples::VarUInt.read("\x80\x80\x01", :max_octets => 2)
  end
  assert_raise(BinData::EncodeError) do
    CustomPrimitiveExamples::VarUInt.new(16384, :max_octets => 2).to_binary_s
  end
end

assert('record-backed Primitive get and set implement fixed-point wire fixtures') do
  [[1.25, "\x7d\x00"], [-2.5, "\x06\xff"], [0.0, "\x00\x00"]].each do |fixture|
    number, bytes = fixture
    object = CustomPrimitiveExamples::FixedPoint.new(number)
    assert_equal number, object.value
    assert_equal bytes.b, object.to_binary_s
    assert_equal 2, object.num_bytes
    assert_equal number, CustomPrimitiveExamples::FixedPoint.read_exact(bytes).value
  end
  assert_equal 0.0, CustomPrimitiveExamples::FixedPoint.new.value
  assert_equal "\x0f\x00".b, CustomPrimitiveExamples::FixedPoint.new(1.5, :scale => 10).to_binary_s
end

assert('Primitive Pascal strings compute their length and return detached scalar snapshots') do
  object = CustomPrimitiveExamples::PascalString.new('hello')
  assert_equal "\x05hello".b, object.to_binary_s
  assert_equal 'hello', object.value
  assert_equal 5, object.byte_count
  copy = object.snapshot
  copy << '!'
  assert_equal 'hello', object.value
  assert_equal ''.b, CustomPrimitiveExamples::PascalString.read_exact("\x00").value
  assert_equal "ab\0".b, CustomPrimitiveExamples::PascalString.read_exact("\x03ab\0").value
  assert_raise(BinData::TruncatedError) { CustomPrimitiveExamples::PascalString.read("\x03ab") }
  assert_raise(RangeError) { CustomPrimitiveExamples::PascalString.new('a' * 256).to_binary_s }
end

assert('custom primitives are reusable field and array types with ordinary Ruby values') do
  BinData.register(:fixture_varuint, CustomPrimitiveExamples::VarUInt)
  klass = Class.new(BinData::Record) do
    uint8 :scale
    field CustomPrimitiveExamples::FixedPoint, :reading, :scale => :scale
    array :names, :type => CustomPrimitiveExamples::PascalString, :initial_length => 2
    array :numbers, :type => :fixture_varuint, :initial_length => 3
    fixture_varuint :last
  end
  values = {:scale => 10, :reading => 1.5, :names => ['A', 'BC'], :numbers => [0, 128, 300], :last => 127}
  expected = "\x0a\x0f\x00\x01A\x02BC\x00\x80\x01\xac\x02\x7f".b
  object = klass.new(values)
  assert_equal expected, object.to_binary_s
  decoded = klass.read_exact(expected)
  assert_equal values, decoded.snapshot
  assert_true decoded.reading.is_a?(::Float)
  assert_true decoded.names[0].is_a?(::String)
  assert_true decoded.numbers[0].is_a?(::Integer)
end

assert('custom primitive defaults clear lifecycle and numeric value delegation are consistent') do
  klass = CustomPrimitiveExamples::VarUInt
  object = klass.new(:initial_value => 7)
  assert_true object.clear?
  assert_equal 7, object.value
  object.assign(klass.new(9))
  assert_false object.clear?
  assert_equal 9, object.to_i
  assert_equal 11, object + 2
  assert_equal [2, 9], object.coerce(2)
  assert_true object.respond_to?(:+)
  object.clear
  assert_true object.clear?
  assert_equal 7, object.value
  object.read_exact("\x01")
  assert_false object.clear?
  assert_equal 1, object.value
  assert_raise(ArgumentError) { object.assign(nil) }
  text = CustomPrimitiveExamples::PascalString.new('x')
  text.clear
  assert_equal '', text.value
  assert_equal "\0".b, text.to_binary_s
end

assert('Primitive reads preserve get results until the write-time set hook runs') do
  klass = Class.new(BinData::Primitive) do
    int8 :encoded
    def get; encoded; end
    def set(value); self.encoded = value.abs; end
  end
  object = klass.new(-7)
  assert_equal 7, object.value
  object.read_exact("\xff")
  assert_equal(-1, object.value)
  assert_equal(-1, object.encoded)
  assert_equal "\x01".b, object.to_binary_s
  assert_equal(-1, object.value)
  assert_equal 1, object.encoded
  retained = Class.new(BinData::Primitive) do
    uint8 :marker, :initial_value => 99
    uint8 :payload
    def get; payload; end
    def set(value); self.payload = value; end
  end
  object = retained.read_exact("\xa1\x07")
  assert_equal 7, object.value
  assert_equal "\xa1\x07".b, object.to_binary_s
  object.assign(8)
  assert_equal "\xa1\x08".b, object.to_binary_s
end

assert('custom default expressions use their own scope and supplied expressions use the parent') do
  custom = Class.new(CustomPrimitiveExamples::VarUInt) do
    default_parameter :seed => 5, :initial_value => -> { eval_parameter(:seed) + 1 }
  end
  klass = Class.new(BinData::Record) do
    uint8 :seed
    field custom, :defaulted
    field custom, :supplied, :initial_value => -> { seed + 1 }
  end
  assert_equal 6, custom.new.value
  assert_equal 8, custom.new(:seed => 7).value
  object = klass.new(:seed => 9)
  assert_equal 6, object.defaulted
  assert_equal 10, object.supplied
  assert_equal "\x09\x06\x0a".b, object.to_binary_s
end

assert('Primitive private schemas support anonymous fields, packed bits and nested struct blocks') do
  packed = Class.new(BinData::Primitive) do
    bit3 :kind
    bit5 :flags
    def get; (kind << 5) | flags; end
    def set(value)
      self.kind = value >> 5
      self.flags = value & 31
    end
  end
  assert_equal "\xad".b, packed.new(173).to_binary_s
  assert_equal 173, packed.read_exact("\xad").value
  compound = Class.new(BinData::Primitive) do
    uint8 :value => 165
    struct :parts do
      uint8 :high
      uint8 :low
    end
    def get; (parts.high << 8) | parts.low; end
    def set(value)
      self.parts = {:high => value >> 8, :low => value & 255}
    end
  end
  assert_equal "\xa5\x12\x34".b, compound.new(4660).to_binary_s
  assert_equal 4660, compound.read_exact("\xa5\x12\x34").value
end

assert('custom parameters are strict, lazy, inherited and available in private wire fields') do
  assert_raise(BinData::SchemaError) { CustomPrimitiveExamples::SizedText.new }
  assert_raise(BinData::SchemaError) { CustomPrimitiveExamples::SizedText.new(:width => 2, :widht => 2) }
  assert_raise(BinData::SchemaError) { CustomPrimitiveExamples::PascalString.new(:unknown => 2) }
  assert_raise(BinData::SchemaError) { CustomPrimitiveExamples::VarUInt.new(:initial_value => 1, :value => 1) }
  defaulted = Class.new(CustomPrimitiveExamples::SizedText) do
    default_parameter :width => -> { 2 }
  end
  assert_equal 'ab'.b, defaulted.read_exact('ab').value
  assert_equal 'xyz'.b, defaulted.new('xyz', :width => 3).to_binary_s
  object = CustomPrimitiveExamples::SizedPrimitive.new('ab', :width => 2)
  assert_equal 'ab'.b, object.to_binary_s
  assert_equal 'ab'.b, CustomPrimitiveExamples::SizedPrimitive.read_exact('ab', :width => 2).value
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Primitive) { uint8 :value }
  end
end

assert('bound primitive parameters see the parent record and current array index') do
  klass = Class.new(BinData::Record) do
    uint8 :width
    field CustomPrimitiveExamples::SizedPrimitive, :label, :width => :width
    array :segments, :type => [CustomPrimitiveExamples::SizedText, {:width => -> { index + 1 }}],
                    :initial_length => 3
  end
  values = {:width => 2, :label => 'xy', :segments => ['A', 'BC', 'DEF']}
  expected = "\x02xyABCDEF".b
  assert_equal expected, klass.new(values).to_binary_s
  assert_equal values, klass.read_exact(expected).snapshot
  named_length = Class.new(CustomPrimitiveExamples::SizedText) do
    mandatory_parameter :length
    default_parameter :width => -> { eval_parameter(:length) }
  end
  outer = Class.new(BinData::Record) do
    uint8 :outer_length
    field named_length, :text, :length => :outer_length
  end
  assert_equal "\x02xy".b, outer.new(:outer_length => 2, :text => 'xy').to_binary_s
  assert_equal 'xy'.b, outer.read_exact("\x02xy").text
end

assert('custom primitive read failures preserve both old scalar value and private fields') do
  object = CustomPrimitiveExamples::PascalString.new('old')
  assert_raise(BinData::DecodeError) { object.read_exact("\x02hi?") }
  assert_equal 'old', object.value
  assert_equal 'old', object.data
  assert_equal 3, object.byte_count
  assert_raise(BinData::TruncatedError) { object.read("\x04new") }
  assert_equal 'old', object.value
  object.read_exact("\x02hi")
  assert_equal 'hi', object.value
  assert_equal 'hi', object.data
  assert_equal 2, object.byte_count
  number = CustomPrimitiveExamples::VarUInt.new(7, :assert => ->(v) { v < 10 })
  assert_raise(BinData::DecodeError) { number.read("\x14") }
  assert_equal 7, number.value
end

assert('computed custom primitives and assertions are checked in fields and arrays') do
  object = CustomPrimitiveExamples::PascalString.new(:value => 'OK')
  assert_equal "\x02OK".b, object.to_binary_s
  assert_raise(ArgumentError) { object.assign('bad') }
  assert_raise(BinData::DecodeError) { object.read("\x02NO") }
  assert_equal 'OK', object.value
  checked = Class.new(BinData::Record) do
    array :items, :type => [CustomPrimitiveExamples::VarUInt, {:assert => ->(v) { v < 3 }}],
                 :initial_length => 2
  end
  assert_equal [1, 2], checked.read_exact("\x01\x02").items
  assert_raise(BinData::DecodeError) { checked.read("\x01\x03") }
  assert_raise(BinData::EncodeError) { checked.new(:items => [1, 3]).to_binary_s }
  zero_arity = Class.new(CustomPrimitiveExamples::VarUInt) do
    default_parameter :assert => -> { value < 3 }
  end
  assert_equal 2, zero_arity.read_exact("\x02").value
  assert_raise(BinData::DecodeError) { zero_arity.read("\x03") }
  expected_value = CustomPrimitiveExamples::VarUInt.new(2, :assert => -> { 2 })
  assert_equal "\x02".b, expected_value.to_binary_s
  assert_raise(BinData::DecodeError) { expected_value.read("\x03") }
  wire_checked = Class.new(CustomPrimitiveExamples::FixedPoint) do
    default_parameter :assert => -> { encoded < 100 }
  end
  enclosing = Class.new(BinData::Record) { field wire_checked, :reading }
  assert_equal 0.5, enclosing.read_exact("\x32\x00").reading
  assert_raise(BinData::DecodeError) { enclosing.read("\x7d\x00") }
  assert_raise(BinData::EncodeError) { enclosing.new(:reading => 1.25).to_binary_s }
end

assert('custom hook reads honor partial input, byte budgets and bounded buffers') do
  source = CustomPrimitiveExamples::ShortInput.new("\xac\x02")
  assert_equal 300, CustomPrimitiveExamples::VarUInt.read(source).value
  assert_equal 2, source.calls
  assert_raise(BinData::LimitError) { CustomPrimitiveExamples::VarUInt.read("\xac\x02", {}, :max_bytes => 1) }
  assert_raise(BinData::LimitError) { CustomPrimitiveExamples::VarUInt.new(300).to_binary_s(:max_bytes => 1) }
  assert_raise(BinData::LimitError) { CustomPrimitiveExamples::VarUInt.new(300).num_bytes(:max_bytes => 1) }
  klass = Class.new(BinData::Record) do
    buffer :contents, :type => CustomPrimitiveExamples::Tail, :length => 2
    uint8 :trailer
  end
  assert_equal({:contents => 'AB'.b, :trailer => 127}, klass.read_exact("AB\x7f").snapshot)
  assert_equal "AB\x7f".b, klass.new(:contents => 'AB', :trailer => 127).to_binary_s
  assert_raise(BinData::EncodeError) { klass.new(:contents => 'ABC').to_binary_s }
  assert_raise(BinData::LimitError) { klass.read("AB\x7f", :max_bytes => 2) }
end

assert('custom hook seeking shares seek and reread budgets and unbounded reads fail clearly') do
  assert_equal 'AB'.b, CustomPrimitiveExamples::Reread.read_exact('AB', {}, :max_bytes => 4).value
  assert_raise(BinData::LimitError) { CustomPrimitiveExamples::Reread.read('AB', {}, :max_bytes => 3) }
  assert_raise(BinData::LimitError) { CustomPrimitiveExamples::Reread.read('AB', {}, :max_seeks => 0) }
  source = CustomPrimitiveExamples::ShortInput.new('AB')
  assert_raise(BinData::CapabilityError) { CustomPrimitiveExamples::Tail.read(source) }
  assert_equal 0, source.calls
  broken = Class.new(BinData::BasePrimitive) do
    def sensible_default; 0; end
    def value_to_binary_string(value); value; end
  end
  assert_raise(BinData::EncodeError) { broken.new.to_binary_s }
end

assert('custom primitives preserve shared aggregate and depth limits') do
  klass = Class.new(BinData::Record) do
    array :items, :type => CustomPrimitiveExamples::PascalString, :initial_length => 2
  end
  object = klass.new(:items => ['A', 'B'])
  assert_equal "\x01A\x01B".b, object.to_binary_s(:max_total_elements => 2)
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_total_elements => 1) }
  assert_raise(BinData::LimitError) { object.to_binary_s(:max_depth => 2) }
  assert_raise(BinData::LimitError) { klass.read("\x01A\x01B", :max_depth => 2) }
end
