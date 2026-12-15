# Common until_valid behavior. Input junk is intentionally replaced by zero
# padding when the parsed object is serialized, as in upstream BinData.
module ScanningDifferential
  class HeaderScan < BinData::Skip
    uint16be :identifier, :assert => 0x1234
  end

  class VersionedHeaderScan < HeaderScan
    uint8 :version, :assert => 1
  end

  class WordProbe < BinData::Uint16be
    default_parameter :assert => 0x1234
  end

  def self.capture(*arguments)
    FeatureDifferential.capture(*arguments)
  end

  def self.run
    results = []
    klass = Class.new(BinData::Record) do
      skip :until_valid => [:string, {:length => 2, :assert => 'AB'.b}]
      string :marker, :length => 2
      uint8 :code
    end
    results << capture('scan-descriptor-tuple', klass.read("junkAB\x07".b), '00000000414207', lambda { |bytes| klass.read(bytes) })
    results << capture('scan-initial-candidate', klass.read("AB\x08".b), '414208', lambda { |bytes| klass.read(bytes) })

    schema = Class.new(BinData::Record) do
      skip do
        string :marker, :length => 2, :assert => 'MG'.b
        uint8 :version, :assert => 1
      end
      string :marker, :length => 2
      uint8 :version
    end
    results << capture('scan-inline-validation', schema.read("xxMG\0MG\x01".b),
      '00000000004d4701', lambda { |bytes| schema.read(bytes) })

    inherited = Class.new(BinData::Record) do
      scanning_differential_versioned_header_scan
      uint16be :identifier
      uint8 :version
    end
    results << capture('scan-inherited-validator', inherited.read("\0\x12\x34\0\x12\x34\x01".b),
      '00000000123401', lambda { |bytes| inherited.read(bytes) })

    multiple = Class.new(BinData::Record) do
      skip :until_valid => [:string, {:length => 1, :assert => 'A'.b}]
      string :alpha, :length => 1
      skip :until_valid => [:string, {:length => 1, :assert => 'B'.b}]
      string :beta, :length => 1
    end
    results << capture('scan-multiple-fields', multiple.read('xAyzB'.b),
      '0041000042', lambda { |bytes| multiple.read(bytes) })

    overlap = Class.new(BinData::Record) do
      skip :until_valid => [:string, {:length => 5, :assert => 'ABABY'.b}]
      string :marker, :length => 5
    end
    results << capture('scan-overlapping-candidates', overlap.read('ABABXABABY'.b),
      '00000000004142414259', lambda { |bytes| overlap.read(bytes) })

    packed = Class.new(BinData::Record) do
      bit3 :prefix
      skip :until_valid => [:string, {:length => 2, :assert => 'AB'.b}]
      string :marker, :length => 2
      uint8 :code
    end
    results << capture('scan-after-packed-bits', packed.read("\xa0junkAB\x09".b),
      'a000000000414209', lambda { |bytes| packed.read(bytes) })

    custom = Class.new(BinData::Record) do
      skip :until_valid => WordProbe
      uint16be :identifier
      uint8 :code
    end
    results << capture('scan-custom-scalar', custom.read("xx\x12\x34\x56".b),
      '0000123456', lambda { |bytes| custom.read(bytes) })

    options = {:until_valid => [:string, {:length => 2, :assert => 'AB'.b}]}
    results << capture('scan-standalone-retained-size', BinData::Skip.read('xxAB'.b, options),
      '0000', lambda { |bytes| BinData::Skip.read(bytes + 'AB'.b, options) })
    results
  end
end
