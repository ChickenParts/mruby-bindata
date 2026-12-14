# Common-subset array and layout fixtures for the isolated differential workers.
# Literal expected bytes are independent of either implementation's serializer.
module ArrayLayoutDifferential
  def self.capture(*arguments)
    FeatureDifferential.capture(*arguments)
  end

  def self.resizable(options)
    # Upstream always permits output to differ from initial_length. Locally
    # this is an explicit opt-in; the read count remains unchanged in both.
    options = options.dup
    options[:strict_length] = false if ARGV[1] == 'ours'
    options
  end

  def self.run
    results = []

    klass = Class.new(BinData::Record) do
      array :items, :type => :uint16be, :read_until => lambda { element == 0 }
      uint8 :trailer
    end
    object = klass.new(:items => [0x1234, 0xff00, 0], :trailer => 7)
    results << capture('array-sentinel-words', object, '1234ff00000007', lambda { |bytes| klass.read(bytes) })

    options = {:type => :uint8, :read_until => lambda { element == 0 }}
    results << capture('array-standalone-sentinel', BinData::Array.new([1, 255, 0], options),
                       '01ff00', lambda { |bytes| BinData::Array.read(bytes, options) })

    klass = Class.new(BinData::Record) do
      uint8 :item_count
      array :items, :type => :uint8, :read_until => lambda { array.length == item_count && index + 1 == item_count }
    end
    results << capture('array-predicate-prefix', klass.new(:item_count => 3, :items => [1, 2, 255]),
                       '030102ff', lambda { |bytes| klass.read(bytes) })

    klass = Class.new(BinData::Record) do
      array :items, :read_until => lambda { element.kind == 0 } do
        struct do
          uint8 :kind
          stringz :label
        end
      end
      uint8 :trailer
    end
    object = klass.new(:items => [{:kind => 1, :label => 'a'}, {:kind => 0, :label => ''}], :trailer => 9)
    results << capture('array-sentinel-records', object, '016100000009', lambda { |bytes| klass.read(bytes) })

    [[], [0x1234, 0xabcd]].each_with_index do |values, index|
      options = {:type => :uint16be, :read_until => :eof}
      expected = index == 0 ? '' : '1234abcd'
      results << capture("array-eof-words-#{index}", BinData::Array.new(values, options),
                         expected, lambda { |bytes| BinData::Array.read(bytes, options) })
    end

    options = {:type => :stringz, :read_until => :eof}
    results << capture('array-eof-stringz', BinData::Array.new(['a', 'bc'], options),
                       '6100626300', lambda { |bytes| BinData::Array.read(bytes, options) })
    options = {:type => FeatureDifferential::VarUInt, :read_until => :eof}
    results << capture('array-eof-varints', BinData::Array.new([0, 127, 300, 16_384], options),
                       '007fac02808001', lambda { |bytes| BinData::Array.read(bytes, options) })

    options = {:type => :bit1, :read_until => :eof}
    results << capture('array-eof-bits', BinData::Array.new([1, 0, 1, 0, 0, 1, 0, 1], options),
                       'a5', lambda { |bytes| BinData::Array.read(bytes, options) })
    options = {:type => :bit3, :read_until => :eof}
    results << capture('array-eof-crossing-bits', BinData::Array.new([1, 2, 3, 4, 5, 6, 7, 0], options),
                       '29cbb8', lambda { |bytes| BinData::Array.read(bytes, options) })

    klass = Class.new(BinData::Record) do
      bit2 :prefix
      array :items, :type => :bit2, :read_until => lambda { element == 0 }
      bit2 :suffix
    end
    results << capture('array-sentinel-packed', klass.new(:prefix => 2, :items => [1, 3, 0], :suffix => 2),
                       '9c80', lambda { |bytes| klass.read(bytes) })

    options = {:initial_length => 2,
               :type => [:array, {:type => :uint8, :read_until => lambda { element == 0 }}]}
    results << capture('array-nested-sentinels', BinData::Array.new([[1, 0], [2, 3, 0]], options),
                       '0100020300', lambda { |bytes| BinData::Array.read(bytes, options) })
    options = {:read_until => :eof, :type => [:array, {:type => :uint8, :initial_length => 2}]}
    results << capture('array-eof-fixed-rows', BinData::Array.new([[1, 2], [255, 4]], options),
                       '0102ff04', lambda { |bytes| BinData::Array.read(bytes, options) })

    options = {:read_until => lambda { element == 0 },
               :type => [:choice, {:selection => lambda { index % 2 }, :choices => [:uint8, :uint16be]}]}
    results << capture('array-sentinel-choice', BinData::Array.new([3, 0], options),
                       '030000', lambda { |bytes| BinData::Array.read(bytes, options) })

    options = {:type => :uint8}
    results << capture('array-default-empty', BinData::Array.new(options),
                       '', lambda { |bytes| BinData::Array.read(bytes, options) })
    klass = Class.new(BinData::Record) do
      array :items, :type => :uint8
      uint8 :marker
    end
    results << capture('array-default-empty-field', klass.new(:marker => 3),
                       '03', lambda { |bytes| klass.read(bytes) })

    options = {:type => :uint16le, :initial_length => 2}
    results << capture('array-standalone-fixed', BinData::Array.new([0x1234, 0x5678], options),
                       '34127856', lambda { |bytes| BinData::Array.read(bytes, options) })
    options = {:type => :uint8, :initial_length => 3}
    object = BinData::Array.new([1, 2, 3], options)
    object[1] = 255
    results << capture('array-fixed-assignment', object, '01ff03', lambda { |bytes| BinData::Array.read(bytes, options) })
    options = {:type => :uint8, :read_until => :eof}
    object = BinData::Array.new([1], options)
    object.push(2)
    object.unshift(0)
    object.insert(1, 255)
    results << capture('array-explicit-mutations', object, '00ff0102', lambda { |bytes| BinData::Array.read(bytes, options) })
    options = resizable(:type => :uint8, :initial_length => 1)
    object = BinData::Array.new([1], options)
    object[3] = 255
    results << capture('array-resize-opt-in', object, '010000ff', lambda { |bytes| BinData::Array.read(bytes, options) })

    [[:fixed, [0, 128, 255], '0080ff'], [:eof, [0, 1, 128, 255], '000180ff'],
     [:fixed, [], ''], [:eof, [], ''], [:empty, [], '']].each_with_index do |entry, index|
      mode, values, expected = entry
      options = mode == :fixed ? {:initial_length => values.length} : (mode == :eof ? {:read_until => :eof} : {})
      results << capture("uint8-array-mode-#{index}", BinData::Uint8Array.new(values, options),
                         expected, lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    end
    options = {:initial_length => 3}
    object = BinData::Uint8Array.new([0, 0, 0], options)
    object[1] = 255
    object[2] = 128
    results << capture('uint8-array-fixed-assignment', object, '00ff80', lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    options = {:read_until => :eof}
    object = BinData::Uint8Array.new([2], options)
    object.unshift(0)
    object << 255
    results << capture('uint8-array-explicit-mutations', object, '0002ff', lambda { |bytes| BinData::Uint8Array.read(bytes, options) })
    options = resizable(:initial_length => 1)
    results << capture('uint8-array-resize-opt-in', BinData::Uint8Array.new([0, 128, 255], options),
                       '0080ff', lambda { |bytes| BinData::Uint8Array.read(bytes, options) })

    klass = Class.new(BinData::Record) do
      uint8 :byte_count
      uint8_array :payload, :initial_length => :byte_count
      uint8 :trailer
    end
    results << capture('uint8-array-counted-field', klass.new(:byte_count => 3, :payload => [0, 128, 255], :trailer => 7),
                       '030080ff07', lambda { |bytes| klass.read(bytes) })
    options = {:type => [:uint8_array, {:initial_length => 2}], :initial_length => 2}
    results << capture('uint8-array-nested', BinData::Array.new([[0, 255], [128, 1]], options),
                       '00ff8001', lambda { |bytes| BinData::Array.read(bytes, options) })

    klass = Class.new(BinData::Record) do
      uint8 :prefix
      skip :length => 3
      uint8 :suffix
    end
    results << capture('layout-skip-length', klass.new(:prefix => 0x12, :suffix => 0x34),
                       '1200000034', lambda { |bytes| klass.read(bytes) })
    klass = Class.new(BinData::Record) do
      uint8 :tag
      uint16be :number, :byte_align => 4
      uint8 :tail
    end
    results << capture('layout-field-alignment', klass.new(:tag => 0x11, :number => 0x2233, :tail => 0x44),
                       '11000000223344', lambda { |bytes| klass.read(bytes) })
    klass = Class.new(BinData::Record) do
      uint8 :prefix
      struct :child do
        uint8 :tag
        uint8 :number, :byte_align => 4
      end
      uint8 :suffix
    end
    object = klass.new(:prefix => 0x10, :child => {:tag => 0x20, :number => 0x30}, :suffix => 0x40)
    results << capture('layout-nested-alignment', object, '10200000003040', lambda { |bytes| klass.read(bytes) })
    klass = Class.new(BinData::Record) do
      bit3 :prefix
      resume_byte_alignment
      bit3 :suffix
    end
    results << capture('layout-resume-bits', klass.new(:prefix => 5, :suffix => 3),
                       'a060', lambda { |bytes| klass.read(bytes) })
    klass = Class.new(BinData::Record) do
      bit3 :prefix
      skip :length => 0
      bit3 :suffix
    end
    results << capture('layout-zero-skip-bits', klass.new(:prefix => 5, :suffix => 3),
                       'a060', lambda { |bytes| klass.read(bytes) })
    klass = Class.new(BinData::Record) do
      bit3 :prefix
      bit3 :middle, :byte_align => 1
      bit2 :suffix
    end
    results << capture('layout-aligned-bits', klass.new(:prefix => 5, :middle => 3, :suffix => 2),
                       'a070', lambda { |bytes| klass.read(bytes) })
    klass = Class.new(BinData::Record) do
      uint8 :prefix
      skip :to_abs_offset => 4
      uint8 :suffix
    end
    results << capture('layout-absolute-skip', klass.new(:prefix => 1, :suffix => 2),
                       '0100000002', lambda { |bytes| klass.read(bytes) })

    results
  end
end
