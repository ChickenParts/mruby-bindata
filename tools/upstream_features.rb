# Additional common-subset cases. This file runs only in a differential worker,
# after either the local implementation or the pinned upstream has been loaded.
module FeatureDifferential
  class FixedHundredths < BinData::Primitive
    int16le :units
    def get; units / 100.0; end
    def set(value); self.units = (value * 100).round; end
  end

  class PascalText < BinData::Primitive
    uint8 :byte_count
    string :text, :read_length => :byte_count
    def get; text.to_s; end
    def set(value)
      self.byte_count = value.bytesize
      self.text = value
    end
  end

  class VarUInt < BinData::BasePrimitive
    def sensible_default; 0; end
    def read_and_return_value(io)
      number, shift = 0, 0
      loop do
        byte = io.readbytes(1).getbyte(0)
        number |= (byte & 127) << shift
        break if byte < 128
        shift += 7
      end
      number
    end
    def value_to_binary_string(value)
      bytes = ''.b
      loop do
        byte = value & 127
        value >>= 7
        bytes << (value == 0 ? byte : byte | 128).chr
        break if value == 0
      end
      bytes
    end
  end

  def self.capture(name, object, expected, decoder)
    assigned = normalize(object)
    bytes = object.to_binary_s
    {
      'name' => name, 'hex' => bytes.unpack1('H*'),
      'expected_hex' => expected, 'num_bytes' => object.num_bytes,
      'assigned' => assigned, 'decoded' => normalize(decoder.call(from_hex(expected)))
    }
  end

  # A bit-string oracle independent of the implementation's shift/chunk codec.
  def self.bit_fixture(value, width, order)
    digits = (value % (2 ** width)).to_s(2).rjust(width, '0')
    digits = digits.reverse if order == :little
    digits += '0' * ((8 - digits.length % 8) % 8)
    digits.scan(/.{8}/).map do |group|
      (order == :little ? group.reverse : group).to_i(2).to_s(16).rjust(2, '0')
    end.join
  end

  def self.run
    results = []
    [1, 2, 3, 7, 9, 31, 32, 33, 63, 64, 65, 127, 129, 257].each do |width|
      [false, true].each do |signed|
        next if signed && width == 1 # This library additionally supports Sbit1.
        upper = (1 << (signed ? width - 1 : width)) - 1
        lower = signed ? -(1 << (width - 1)) : 0
        values = (signed ? [lower, -1, 0, upper] : [0, [3, upper].min, upper]).uniq
        [:big, :little].each do |order|
          name = "#{signed ? 'Sbit' : 'Bit'}#{width}#{order == :little ? 'le' : ''}"
          klass = BinData.const_get(name)
          values.each do |number|
            results << capture("bits-#{name}-#{number}", klass.new(number),
                               bit_fixture(number, width, order), lambda { |bytes| klass.read(bytes) })
          end
        end
      end
    end

    [:big, :little].each do |order|
      klass = Class.new(BinData::Record)
      suffix = order == :little ? 'le' : ''
      klass.send("bit3#{suffix}", :alpha)
      klass.send("bit9#{suffix}", :beta)
      klass.send("sbit5#{suffix}", :adjustment)
      object = klass.new(:alpha => 5, :beta => 303, :adjustment => -7)
      results << capture("bits-cross-#{order}", object, order == :big ? 'b2fc80' : '7d9901', lambda { |bytes| klass.read(bytes) })
    end
    klass = Class.new(BinData::Record) do
      uint8 :width
      bit :number, :nbits => :width
      sbit :adjustment, :nbits => lambda { width + 1 }
    end
    results << capture('bits-dynamic', klass.new(:width => 3, :number => 5, :adjustment => -3), '03ba', lambda { |bytes| klass.read(bytes) })
    klass = Class.new(BinData::Record) do
      bit3 :alpha
      bit3le :beta
      bit2le :gamma
      uint8 :marker
      bit4 :delta
      bit4 :epsilon
    end
    results << capture('bits-order-switch', klass.new(:alpha => 5, :beta => 5, :gamma => 2, :marker => 170, :delta => 10, :epsilon => 3),
                       'a015aaa3', lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Record) do
      struct :header do
        uint16be :identifier
        uint16le :flags
      end
      array :records, :initial_length => 2 do
        struct do
          uint8 :kind
          uint16be :number
        end
      end
    end
    object = klass.new(:header => {:identifier => 0x1234, :flags => 0x5678},
                       :records => [{:kind => 1, :number => 0x2345}, {:kind => 2, :number => 0x6789}])
    results << capture('compound-inline-mixed', object, '12347856012345026789', lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Record) do
      uint8 :kind
      choice :body, :selection => :kind do
        uint16le 1
        struct 2 do
          uint8 :code
          string :text, :length => 2
        end
        uint8 :default
      end
    end
    [[1, 0x1234, '013412'], [2, {:code => 7, :text => 'ab'}, '02076162'], [9, 42, '092a']].each do |kind, body, expected|
      results << capture("compound-choice-#{kind}", klass.new(:kind => kind, :body => body), expected, lambda { |bytes| klass.read(bytes) })
    end

    selection = 0
    options = {:selection => lambda { selection }, :choices => {0 => :uint16le, 1 => :uint16be}, :copy_on_change => true}
    object = BinData::Choice.new(0x1234, options)
    results << capture('compound-copy-little', object, '3412', lambda { |bytes| BinData::Choice.new(options).read(bytes) })
    selection = 1
    results << capture('compound-copy-big', object, '1234', lambda { |bytes| BinData::Choice.new(options).read(bytes) })

    klass = Class.new(BinData::Record) do
      uint8 :flags
      uint16le :extra, :onlyif => lambda { flags == 1 }
      uint8 :reserved, :initial_value => 9
      hide :reserved
      uint8 :initial_value => 7
      virtual :doubled, :value => lambda { flags * 2 }
    end
    results << capture('compound-conditional-present', klass.new(:flags => 1, :extra => 0x1234), '0134120907', lambda { |bytes| klass.read(bytes) })
    results << capture('compound-conditional-absent', klass.new(:flags => 0), '000907', lambda { |bytes| klass.read(bytes) })

    params = {:fields => [[:uint16be, :number], [:string, :text, {:length => 2}]]}
    results << capture('compound-standalone-struct', BinData::Struct.new({:number => 0x1234, :text => 'ab'}, params),
                       '12346162', lambda { |bytes| BinData::Struct.new(params).read(bytes) })

    [[FixedHundredths, 1.25, '7d00'], [FixedHundredths, -2.5, '06ff'],
     [PascalText, 'hello', '0568656c6c6f'], [VarUInt, 300, 'ac02'],
     [VarUInt, 0, '00'], [VarUInt, (1 << 35) + 1, '818080808001']].each_with_index do |entry, index|
      type, value, expected = entry
      results << capture("primitive-#{index}", type.new(value), expected, lambda { |bytes| type.read(bytes) })
    end
    klass = Class.new(BinData::Record) do
      array :labels, :type => PascalText, :initial_length => 2
      array :numbers, :type => VarUInt, :initial_length => 2
    end
    object = klass.new(:labels => ['a', 'bc'], :numbers => [127, 300])
    results << capture('primitive-arrays', object, '01610262637fac02', lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Record) do
      default_parameter :width => 2
      string :text, :length => :width
    end
    results << capture('parameter-default', klass.new(:text => 'ab'), '6162', lambda { |bytes| klass.new.read(bytes) })
    results << capture('parameter-override', klass.new({:text => 'abc'}, :width => 3), '616263', lambda { |bytes| klass.new({}, :width => 3).read(bytes) })
    klass = Class.new(BinData::Record) do
      array :text, :initial_length => 3, :type => [:string, {:length => lambda { index + 1 }}]
    end
    results << capture('parameter-array-index', klass.new(:text => ['a', 'bc', 'def']), '616263646566', lambda { |bytes| klass.read(bytes) })
    results
  end
end
