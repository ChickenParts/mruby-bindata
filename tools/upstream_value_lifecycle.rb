# Common lifecycle, standalone wrapper and byte-slice fixtures for the pinned
# upstream worker. General typed-array slice methods are local extensions.
module ValueLifecycleDifferential
  class HookByte < BinData::BasePrimitive
    attr_reader :shared_calls, :instance_calls, :token

    def initialize_shared_instance
      super
      @shared_calls = (@shared_calls || 0) + 1
      @token = Object.new
    end

    def initialize_instance
      super
      @instance_calls = (@instance_calls || 0) + 1
    end

    def sensible_default; 7; end
    def read_and_return_value(io); io.readbytes(1).getbyte(0); end
    def value_to_binary_string(value); value.chr.b; end
  end

  class SizedByte < HookByte
    def do_num_bytes; 1.125; end
  end

  class Header < BinData::Buffer
    default_parameter :length => 3
    uint8 :tag
    uint16le :identifier
  end

  def self.capture(*args); FeatureDifferential.capture(*args); end

  def self.run
    results = []

    prototype = HookByte.new(99)
    object = prototype.new
    entry = capture('lifecycle-prototype-default', object, '07', lambda { |bytes| HookByte.read(bytes) })
    entry['lifecycle'] = [object.shared_calls, object.instance_calls, object.token.equal?(prototype.token), prototype.snapshot]
    results << entry
    object = prototype.new(42)
    results << capture('lifecycle-prototype-value', object, '2a', lambda { |bytes| HookByte.read(bytes) })
    object.clear
    entry = capture('lifecycle-prototype-clear', object, '07', lambda { |bytes| HookByte.read(bytes) })
    entry['lifecycle'] = [object.shared_calls, object.instance_calls, object.clear?]
    results << entry
    results << capture('lifecycle-custom-size', SizedByte.new(42), '2a', lambda { |bytes| SizedByte.read(bytes) })

    klass = Class.new(BinData::Record) do
      uint8 :kind, :initial_value => 3
      string :label, :length => 2, :initial_value => 'xy'
    end
    prototype = klass.new(:kind => 9, :label => 'ab')
    results << capture('lifecycle-record-prototype', prototype.new, '037879', lambda { |bytes| klass.read(bytes) })
    object = prototype.new(:kind => 1, :label => 'hi')
    results << capture('lifecycle-record-prototype-value', object, '016869', lambda { |bytes| klass.read(bytes) })

    options = {:initial_length => 2, :type => BinData::Uint16le.new(:initial_value => 7)}
    results << capture('lifecycle-array-prototype-type', BinData::Array.new(options), '07000700',
      lambda { |bytes| BinData::Array.read(bytes, options) })

    options = {:type => :uint16le, :length => 2}
    results << capture('buffer-standalone-integer', BinData::Buffer.new(4660, options), '3412',
      lambda { |bytes| BinData::Buffer.read(bytes, options) })
    options = {:type => :rest, :length => 3}
    results << capture('buffer-standalone-rest', BinData::Buffer.new("a\0b".b, options), '610062',
      lambda { |bytes| BinData::Buffer.read(bytes, options) })
    object = Header.new({:tag => 3, :identifier => 4660}, {})
    object.identifier = 513
    entry = capture('buffer-standalone-inline', object, '030102', lambda { |bytes| Header.read(bytes) })
    entry['raw_num_bytes'] = object.raw_num_bytes
    results << entry
    results << capture('buffer-prototype-new', object.new, '000000', lambda { |bytes| Header.read(bytes) })

    results << capture('rest-standalone-bytes', BinData::Rest.new("\0\xffabc".b), '00ff616263',
      lambda { |bytes| BinData::Rest.read(bytes) })
    results << capture('rest-prototype-new', BinData::Rest.new('old').new, '',
      lambda { |bytes| BinData::Rest.read(bytes) })
    results << capture('remaining-standalone-read', BinData::CountBytesRemaining.read('abc'), '',
      lambda { |bytes| BinData::CountBytesRemaining.read(bytes) })

    options = {:read_until => :eof}
    object = BinData::Uint8Array.new([1, 2, 3, 4], options)
    object[1, 2] = [8, 9, 10]
    results << capture('uint8-array-slice-count', object, '0108090a04',
      lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    object[-3..-2] = [7]
    results << capture('uint8-array-slice-range', object, '01080704',
      lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    object[1...1] = [5, 6]
    results << capture('uint8-array-slice-insert', object, '010506080704',
      lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    object[2..4] = []
    results << capture('uint8-array-slice-delete', object, '010504',
      lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    removed = object.pop(2)
    entry = capture('uint8-array-pop-count', object, '01',
      lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    entry['removed'] = normalize(removed)
    results << entry
    object = BinData::Uint8Array.new([1, 2, 3, 4], options)
    removed = object.shift(2)
    entry = capture('uint8-array-shift-count', object, '0304',
      lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    entry['removed'] = normalize(removed)
    results << entry

    results
  end
end
