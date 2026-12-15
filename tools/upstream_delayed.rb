# Common delayed-I/O examples use independent literal layouts. Bounds and
# cursor-restoration differences are checked separately in the shared suite.
module DelayedDifferential
  class Indexed < BinData::Record
    auto_call_delayed_io
    uint8 :data_offset
    uint8 :data_length
    delayed_io :payload, :read_abs_offset => :data_offset do
      string :data, :read_length => :data_length
    end
  end

  def self.capture(*args); FeatureDifferential.capture(*args); end

  def self.run
    results = []
    [[2, '', '0200'], [4, 'ab', '040200006162'], [5, "a\0b".b, '0503000000610062']].each do |offset, payload, hex|
      object = Indexed.new(:data_offset => offset, :data_length => payload.bytesize, :payload => payload)
      results << capture("delayed-indexed-#{offset}", object, hex, lambda { |bytes| Indexed.read(bytes) })
    end

    klass = Class.new(BinData::Record) do
      auto_call_delayed_io
      delayed_io :payload, :read_abs_offset => :data_offset, :type => [:string, { :read_length => :data_length }]
      uint8 :data_offset
      uint8 :data_length
    end
    results << capture('delayed-forward-header', klass.new(:data_offset => 3, :data_length => 2, :payload => 'ab'),
      '0302006162', lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Record) do
      auto_call_delayed_io
      delayed_io :payload, :read_abs_offset => 0 do
        string :text, :read_length => :data_length
      end
      skip :length => 3
      uint8 :data_length, :value => lambda { payload.length }
    end
    results << capture('delayed-backward-footer', klass.new(:payload => 'abc'),
      '61626303', lambda { |bytes| klass.read(bytes) })

    [:big, :little].each do |order|
      klass = Class.new(BinData::Record) do
        auto_call_delayed_io
        endian order
        uint8 :data_offset
        delayed_io :payload, :read_abs_offset => :data_offset, :type => :uint16
      end
      expected = order == :big ? '0300001234' : '0300003412'
      results << capture("delayed-word-#{order}", klass.new(:data_offset => 3, :payload => 4660), expected,
        lambda { |bytes| klass.read(bytes) })
    end

    klass = Class.new(BinData::Record) do
      auto_call_delayed_io
      bit3 :flags
      delayed_io :payload, :read_abs_offset => 1, :type => :uint8
    end
    results << capture('delayed-packed-header', klass.new(:flags => 5, :payload => 66), 'a042',
      lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Record) do
      auto_call_delayed_io
      uint8 :entry_count
      array :directory, :initial_length => :entry_count do
        struct do
          uint8 :data_offset
          delayed_io :payload, :read_abs_offset => :data_offset, :type => :uint16be
        end
      end
    end
    results << capture('delayed-array-directory', klass.new(:entry_count => 2,
      :directory => [{:data_offset => 4, :payload => 4660}, {:data_offset => 7, :payload => 22136}]),
      '020407001234005678', lambda { |bytes| klass.read(bytes) })

    options = {:type => :uint16be, :read_abs_offset => 2}
    object = BinData::DelayedIO.new(4660, options)
    bytes = object.to_binary_s { object.write_now! }
    decoded = BinData::DelayedIO.new(options)
    decoded.read(from_hex('00001234')) { decoded.read_now! }
    results << {'name' => 'delayed-explicit-standalone', 'hex' => bytes.unpack1('H*'),
      'expected_hex' => '00001234', 'num_bytes' => object.num_bytes,
      'assigned' => normalize(object), 'decoded' => normalize(decoded)}
    results
  end
end
