# Registry, parameter and dual endian cases shared by both isolated workers.
# Wire expectations are literal fixtures, independent of either serializer.
module RegistryEndianDifferential
  module Words
    class XYZWord < BinData::Uint16be; end
    class FlexibleWordBe < BinData::Uint16be; end
    class FlexibleWordLe < BinData::Uint16le; end
    class WireXYZWord < BinData::Uint16be; end
    class WireFlexibleWordBe < BinData::Uint16be; end
    class WireFlexibleWordLe < BinData::Uint16le; end

    module Nested
      class Lexical < BinData::Record
        xyz_word :head_word
        array :more, :type => :xyz_word, :initial_length => 2
        struct :tail do
          xyz_word :edge_word
        end
      end
    end
  end

  class NamespaceSearch < BinData::Record
    search_namespace :registry_endian_differential_words
    xyz_word :word
  end

  class PrefixSearch < BinData::Record
    search_prefix :wire
    xyz_word :word
  end

  class Template < BinData::Record
    endian :big_and_little
    search_namespace :registry_endian_differential_words
    uint8 :tag
    flexible_word :number
    uint16le :fixed
    array :words, :type => :uint16, :initial_length => 2
    struct :trailer do
      uint16 :marker
    end
  end

  class Extended < Template
    uint16 :tail_word
  end

  class PrefixTemplate < BinData::Record
    endian :big_and_little
    search_prefix :wire
    flexible_word :number
  end

  class ParameterText < BinData::Record
    mandatory_parameter :width
    optional_parameter :unused_width
    mutually_exclusive_parameters :width, :unused_width
    string :text, :length => :width
  end

  class Provider
    def width; 2; end
    def marker; 7; end
  end

  PROVIDER = Provider.new

  class BoundExpressions < BinData::Record
    string :text, :length => PROVIDER.method(:width)
    uint8 :marker, :value => PROVIDER.method(:marker)
    uint16be :number, :assert => 0x1234
  end

  def self.capture(*arguments)
    FeatureDifferential.capture(*arguments)
  end

  def self.run
    results = []
    klass = Words::Nested::Lexical
    object = klass.new(:head_word => 0x1234, :more => [0x5678, 0x9abc], :tail => {:edge_word => 0xdef0})
    results << capture('registry-lexical-compounds', object, '123456789abcdef0', lambda { |bytes| klass.read(bytes) })

    [NamespaceSearch, PrefixSearch].each_with_index do |schema, index|
      results << capture("registry-search-#{index}", schema.new(:word => 0x1234), '1234', lambda { |bytes| schema.read(bytes) })
    end

    values = {:tag => 7, :number => 0x1234, :fixed => 0x5678,
      :words => [0x0102, 0x0304], :trailer => {:marker => 0x9abc}}
    [[TemplateBe, '0712347856010203049abc'],
     [TemplateLe, '073412785602010403bc9a']].each_with_index do |entry, index|
      schema, hex = entry
      results << capture("endian-template-#{index}", schema.new(values), hex, lambda { |bytes| schema.read(bytes) })
      extended = index == 0 ? ExtendedBe : ExtendedLe
      extension = index == 0 ? 'def0' : 'f0de'
      results << capture("endian-inheritance-#{index}", extended.new(values.merge(:tail_word => 0xdef0)),
        hex + extension, lambda { |bytes| extended.read(bytes) })
    end

    [[PrefixTemplateBe, '1234'], [PrefixTemplateLe, '3412']].each_with_index do |entry, index|
      schema, hex = entry
      results << capture("endian-prefix-#{index}", schema.new(:number => 0x1234), hex, lambda { |bytes| schema.read(bytes) })
    end

    [:big, :little].each do |order|
      object = PrefixTemplate.new({:number => 0x1234}, :endian => order)
      schema = order == :big ? PrefixTemplateBe : PrefixTemplateLe
      results << capture("endian-dispatch-#{order}", object, order == :big ? '1234' : '3412', lambda { |bytes| schema.read(bytes) })
    end

    object = ParameterText.new({:text => 'abc'}, :width => 3)
    results << capture('parameter-mandatory-exclusive', object, '616263', lambda { |bytes| ParameterText.read(bytes, :width => 3) })
    klass = Class.new(BinData::Record) do
      uint8 :width
      registry_endian_differential_parameter_text :body, :width => :width
    end
    results << capture('parameter-nested-registered', klass.new(:width => 2, :body => {:text => 'ok'}),
      '026f6b', lambda { |bytes| klass.read(bytes) })

    object = BoundExpressions.new(:text => 'ok', :number => 0x1234)
    results << capture('parameter-bound-methods', object, '6f6b071234', lambda { |bytes| BoundExpressions.read(bytes) })
    results
  end
end
