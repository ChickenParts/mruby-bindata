# Independent fixtures for the upstream Section and IO::Transform common API.
# The local adapter additionally requires an explicit encoded read boundary for
# providers that change stream length; that safety parameter has no wire effect.
require 'bindata/transform/xor' unless defined?(BinData::Transform::Xor)

module SectionDifferential
  class Header < BinData::Section
    default_parameter :transform => lambda { BinData::Transform::Xor.new(255) }
    uint16le :identifier
    bit3 :flags
    bit5 :code
  end

  class RunPairs < BinData::IO::Transform
    transform_changes_stream_length!
    def initialize
      super
      @left, @byte = 0, 0
      @write_byte, @write_count = nil, 0
    end
    def read(count)
      result = ''.b
      while result.bytesize < count
        if @left == 0
          pair = chain_read(2)
          break if pair.nil? || pair.empty?
          @left, @byte = pair.getbyte(0), pair.getbyte(1)
          raise 'invalid repetition pair' if pair.bytesize != 2 || @left == 0
        end
        take = [count - result.bytesize, @left].min
        result << @byte.chr.b * take
        @left -= take
      end
      result.empty? ? nil : result
    end
    def write(bytes)
      bytes.each_byte do |byte|
        if @write_count > 0 && (@write_byte != byte || @write_count == 255)
          chain_write(@write_count.chr.b + @write_byte.chr.b)
          @write_count = 0
        end
        @write_byte = byte
        @write_count += 1
      end
    end
    def after_write_transform
      chain_write(@write_count.chr.b + @write_byte.chr.b) if @write_count > 0
    end
  end

  class Frame < BinData::IO::Transform
    transform_changes_stream_length!
    def initialize(mode, events)
      super()
      @mode, @events = mode, events
    end
    def before_transform
      @events << :before
      @mode == :read ? chain_read(1) : chain_write('[')
    end
    def read(count); @events << :read; chain_read(count); end
    def write(bytes); @events << :write; chain_write(bytes); end
    def after_read_transform; @events << :after_read; chain_read(1); end
    def after_write_transform; @events << :after_write; chain_write(']'); end
  end

  def self.bounds(encoded, decoded)
    BinData.const_defined?(:SectionBudget) ? {:length => encoded, :decoded_length => decoded} : {}
  end

  def self.capture(*args); FeatureDifferential.capture(*args); end

  def self.run
    results = []
    options = {:transform => lambda { BinData::IO::Transform.new }, :type => :uint16le}
    results << capture('section-identity-word', BinData::Section.new(4660, options), '3412',
      lambda { |bytes| BinData::Section.read(bytes, options) })
    options = {:transform => lambda { BinData::Transform::Xor.new(255) }, :type => [:string, {:read_length => 5}]}
    results << capture('section-xor-hello', BinData::Section.new('hello', options), '979a939390',
      lambda { |bytes| BinData::Section.read(bytes, options) })
    options = {:transform => lambda { BinData::Transform::Xor.new(0) }, :type => [:string, {:read_length => 2}]}
    results << capture('section-xor-zero-key', BinData::Section.new("\0\xff".b, options), '00ff',
      lambda { |bytes| BinData::Section.read(bytes, options) })

    klass = Class.new(BinData::Record) do
      uint8 :prefix
      section :body, :transform => lambda { BinData::Transform::Xor.new(255) } do
        uint16be :identifier
        uint8 :flags
      end
      uint8 :suffix
    end
    object = klass.new(:prefix => 17, :body => {:identifier => 4660, :flags => 86}, :suffix => 34)
    results << capture('section-inline-record', object, '11edcba922', lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Record) do
      array :words, :initial_length => 2 do
        section :transform => lambda { BinData::Transform::Xor.new(255) } do
          uint16be
        end
      end
    end
    results << capture('section-array-values', klass.new(:words => [4660, 22136]), 'edcba987',
      lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Section) do
      default_parameter :transform => lambda { BinData::Transform::Xor.new(32) }
      uint8 :prefix
      section :word, :transform => lambda { BinData::Transform::Xor.new(255) } do
        string :length => 2
      end
      uint8 :suffix
    end
    object = klass.new({:prefix => 1, :word => 'hi', :suffix => 2}, {})
    results << capture('section-nested-layers', object, '21b7b622', lambda { |bytes| klass.read(bytes) })

    object = Header.new({:identifier => 4660, :flags => 5, :code => 17}, {})
    results << capture('section-subclass-bits', object, 'cbed4e', lambda { |bytes| Header.read(bytes) })
    prototype = BinData::Section.new('old', :transform => lambda { BinData::IO::Transform.new },
      :type => [:string, {:read_length => 3}])
    results << capture('section-prototype', prototype.new('new'), '6e6577',
      lambda { |bytes| prototype.new.read(bytes) })

    options = bounds(4, 5).merge(:transform => lambda { RunPairs.new }, :type => [:string, {:length => 5}])
    results << capture('section-repetition-pairs', BinData::Section.new('AAABB', options), '03410242',
      lambda { |bytes| BinData::Section.read(bytes, options) })
    framing = bounds(:encoded_size, 5)
    klass = Class.new(BinData::Record) do
      uint8 :encoded_size, :value => lambda { body.num_bytes }
      section :body, framing.merge(:transform => lambda { RunPairs.new }) do
        uint8 :marker
        string :word, :length => 4
      end
    end
    object = klass.new(:body => {:marker => 65, :word => 'AAAA'})
    entry = capture('section-encoded-length-prefix', object, '020541', lambda { |bytes| klass.read(bytes) })
    entry['section_num_bytes'] = object.body.num_bytes
    results << entry

    events = []
    options = bounds(3, 1).merge(:transform => lambda { Frame.new(:write, events) }, :type => :uint8)
    read_options = bounds(3, 1).merge(:transform => lambda { Frame.new(:read, events) }, :type => :uint8)
    entry = capture('section-frame-hooks', BinData::Section.new(65, options), '5b415d',
      lambda { |bytes| BinData::Section.read(bytes, read_options) })
    entry['events'] = events.map(&:to_s)
    results << entry
    results
  end
end
