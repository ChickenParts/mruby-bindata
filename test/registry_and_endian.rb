module RegistryParameterExamples
  module Alpha
    class XYZWord < BinData::Uint16be; end
    class LocalWord < BinData::Uint8; end
    class Uint8 < BinData::Uint16be; end

    class DefaultEntries < BinData::Array
      default_parameters :type => :local_word, :initial_length => 1
    end

    class DefaultChoice < BinData::Choice
      default_parameters :choices => [:local_word], :selection => 0
    end

    class BuiltinClassForms < BinData::Record
      field BinData::Array, :items, :type => :local_word, :initial_length => 1
      field BinData::Buffer, :payload, :type => :local_word, :length => 1
    end

    module Nested
      class Lexical < BinData::Record
        xyz_word :first
        array :remaining, :type => :local_word, :initial_length => 2
        struct :tail do
          xyz_word :last
        end
      end
    end
  end

  module Beta
    class LocalWord < BinData::Uint16le; end

    class CustomClassForms < BinData::Record
      field Alpha::DefaultEntries, :items
      field Alpha::DefaultChoice, :chosen
    end
  end

  class Searched < BinData::Record
    search_namespace 'RegistryParameterExamples::Beta', 'RegistryParameterExamples::Alpha'
    local_word :word
  end

  class OffsetByte < BinData::Primitive
    uint8 :encoded
    def get; encoded - 1; end
    def set(value); self.encoded = value + 1; end
  end

  class ReusableChoice < BinData::Choice
    default_parameter :selection => 0
    uint8 0
    uint16be 1
  end

  class CustomFields < BinData::Record
    offset_byte :number
    reusable_choice :variant
  end

  module PrefixLeft
    class WireWord < BinData::Uint8; end
  end
  module PrefixRight
    class WireWord < BinData::Uint16be; end
  end

  class LateRecord < BinData::Record
    uint8 :number
  end
  LateScalar = Class.new(BinData::Uint8)
end

assert('automatic type names normalize acronyms namespaces and late named classes') do
  assert_equal 'xyz_camel_case', BinData::Registry.underscore_name('XYZCamelCase')
  assert_equal 'outer_http_header', BinData::Registry.underscore_name('Outer::HTTPHeader')
  assert_equal :registry_parameter_examples_alpha_xyz_word, RegistryParameterExamples::Alpha::XYZWord.bindata_name
  assert_equal RegistryParameterExamples::LateScalar, BinData.lookup(:registry_parameter_examples_late_scalar)
  assert_equal RegistryParameterExamples::LateRecord, BinData::RegisteredClasses.lookup('', 'RegistryParameterExamples::LateRecord')
  assert_equal RegistryParameterExamples::Alpha::XYZWord, BinData::RegisteredClasses.lookup('RegistryParameterExamples::Alpha::Nested', :xyz_word)
  assert_raise(BinData::UnRegisteredTypeError) { BinData::RegisteredClasses.lookup('', :local_word) }
end

assert('lexical and ordered namespace search propagate through compound descriptors') do
  object = RegistryParameterExamples::Alpha::Nested::Lexical.new(
    :first => 0x1234, :remaining => [5, 6], :tail => {:last => 0x789a})
  assert_equal "\x12\x34\x05\x06\x78\x9a".b, object.to_binary_s
  assert_equal object.snapshot, object.class.read_exact(object.to_binary_s).snapshot
  assert_equal "\x34\x12".b, RegistryParameterExamples::Searched.new(:word => 0x1234).to_binary_s
  inline = BinData::Struct.new(:fields => [[:local_word, :word]],
    :search_namespace => ['RegistryParameterExamples::Beta'])
  inline.word = 0x1234
  assert_equal "\x34\x12".b, inline.to_binary_s
  assert_raise(BinData::SchemaError) { RegistryParameterExamples::Searched.search_namespace(:later) }
end

assert('automatic primitive and choice registration keeps library builtins authoritative') do
  object = RegistryParameterExamples::CustomFields.new(:number => 6, :variant => 8)
  assert_equal "\x07\x08".b, object.to_binary_s
  assert_equal({:number => 6, :variant => 8}, object.class.read_exact(object.to_binary_s).snapshot)
  builtin = BinData.type(:uint8, {}, :namespace => 'RegistryParameterExamples::Alpha')
  assert_equal 8, builtin.bits
  assert_equal 16, BinData.type(:registry_parameter_examples_alpha_uint8).bits
  assert_raise(BinData::SchemaError) { BinData.register(:Uint8, RegistryParameterExamples::Alpha::XYZWord) }
end

assert('builtin class forms retain declaration hints while custom classes retain lexical hints') do
  builtin = RegistryParameterExamples::Alpha::BuiltinClassForms.new(:items => [7], :payload => 8)
  assert_equal "\x07\x08".b, builtin.to_binary_s
  assert_equal builtin.snapshot, builtin.class.read_exact(builtin.to_binary_s).snapshot
  custom = RegistryParameterExamples::Beta::CustomClassForms.new(:items => [7], :chosen => 9)
  assert_equal "\x07\x09".b, custom.to_binary_s
  assert_equal custom.snapshot, custom.class.read_exact(custom.to_binary_s).snapshot
end

assert('prefix lookup is ordered and rejects ambiguous global short names') do
  left = 'RegistryParameterExamples::PrefixLeft'
  right = 'RegistryParameterExamples::PrefixRight'
  assert_equal RegistryParameterExamples::PrefixLeft::WireWord,
    BinData::RegisteredClasses.lookup(left, :word, :search_prefix => :wire)
  assert_equal RegistryParameterExamples::PrefixRight::WireWord,
    BinData::RegisteredClasses.lookup(right, :word, :search_prefix => :wire)
  assert_raise(BinData::SchemaError) do
    BinData::RegisteredClasses.lookup('', :word, :search_prefix => :wire)
  end
  klass = Class.new(BinData::Record) do
    search_prefix :absent, :registry_parameter_examples_alpha
    xyz_word :word
  end
  assert_equal "\x12\x34".b, klass.new(:word => 0x1234).to_binary_s
end

assert('registry collisions are rejected after normalization and unregister is explicit') do
  registry = BinData::Registry.new
  first, second = RegistryParameterExamples::LateRecord, RegistryParameterExamples::LateScalar
  registry.register('Example', :HTTPHeader, first)
  assert_equal first, registry.lookup(:example, :http_header)
  assert_equal first, registry.register(:example, :http_header, first)
  assert_raise(BinData::SchemaError) { registry.register(:example, :HttpHeader, second) }
  assert_equal first, registry.unregister(:example, :http_header)
  assert_raise(BinData::UnRegisteredTypeError) { registry.lookup(:example, :http_header) }
  assert_equal second, registry.register(:example, :http_header, second)
end

module EndianDeclarationExamples
  module Numbers
    class FlexibleWordBe < BinData::Uint16be; end
    class FlexibleWordLe < BinData::Uint16le; end
  end

  class Template < BinData::Record
    endian :big_and_little
    search_namespace 'EndianDeclarationExamples::Numbers'
    uint8 :tag
    flexible_word :word
    uint16le :fixed
    array :numbers, :type => :uint16, :initial_length => 2
    struct :trailer do
      uint16 :marker
    end

    def total; word + numbers[0] + numbers[1]; end
  end

  class Extended < Template
    uint16 :tail
  end

  class ViaPrefix < BinData::Record
    endian :big_and_little
    search_prefix :endian_declaration_examples_numbers
    flexible_word :word
  end

  class Enclosing < BinData::Record
    endian :little
    record :first, :type => Template
    array :others, :type => Template, :initial_length => 1
  end

  LateTemplate = Class.new(BinData::Record) do
    endian :big_and_little
    uint16 :word
  end
end

module EndianCollisionExamples
  class TemplateBe < BinData::Record
    uint8 :original
  end
  Template = Class.new(BinData::Record)
end

assert('dual endian schemas generate named variants with independent literal byte vectors') do
  values = {:tag => 7, :word => 0x1234, :fixed => 0x5678,
    :numbers => [0x0102, 0x0304], :trailer => {:marker => 0x9abc}}
  big = "\x07\x12\x34\x78\x56\x01\x02\x03\x04\x9a\xbc".b
  little = "\x07\x34\x12\x78\x56\x02\x01\x04\x03\xbc\x9a".b
  assert_equal big, EndianDeclarationExamples::TemplateBe.new(values).to_binary_s
  assert_equal little, EndianDeclarationExamples::TemplateLe.new(values).to_binary_s
  assert_equal values, EndianDeclarationExamples::TemplateBe.read_exact(big).snapshot
  assert_equal values, EndianDeclarationExamples::TemplateLe.read_exact(little).snapshot
  assert_equal 0x163a, EndianDeclarationExamples::TemplateLe.new(values).total
  assert_equal EndianDeclarationExamples::TemplateBe, EndianDeclarationExamples::Template.endian_variant(:big)
  assert_equal nil, BinData.lookup(:endian_declaration_examples_template)
  assert_equal EndianDeclarationExamples::TemplateLe,
    BinData::RegisteredClasses.lookup('EndianDeclarationExamples', :template, :endian => :little)
end

assert('dual endian inheritance preserves parent fields accessors and helper methods') do
  values = {:tag => 1, :word => 0x1234, :fixed => 0x5678,
    :numbers => [1, 2], :trailer => {:marker => 0x9abc}, :tail => 0xdef0}
  big = "\x01\x12\x34\x78\x56\x00\x01\x00\x02\x9a\xbc\xde\xf0".b
  little = "\x01\x34\x12\x78\x56\x01\x00\x02\x00\xbc\x9a\xf0\xde".b
  assert_equal big, EndianDeclarationExamples::ExtendedBe.new(values).to_binary_s
  assert_equal little, EndianDeclarationExamples::ExtendedLe.new(values).to_binary_s
  decoded = EndianDeclarationExamples::ExtendedLe.read_exact(little)
  assert_equal values, decoded.snapshot
  assert_equal 0x1237, decoded.total
  assert_equal 5, EndianDeclarationExamples::TemplateBe.fields.length
  assert_equal 6, EndianDeclarationExamples::ExtendedBe.fields.length
end

assert('dual endian constructors readers nested records and prefix resolution select concrete schemas') do
  template = EndianDeclarationExamples::ViaPrefix
  assert_equal "\x34\x12".b, template.new(:endian => :little, :word => 0x1234).to_binary_s
  assert_equal "\x12\x34".b, template.new({:word => 0x1234}, {:endian => :big}).to_binary_s
  assert_equal 0x1234, template.read_exact("\x34\x12", :endian => :little).word
  assert_raise(BinData::SchemaError) { template.new }
  assert_raise(BinData::SchemaError) { template.new(:endian => :native) }
  assert_raise(BinData::SchemaError) { template.new({:endian => :big}, {:endian => :little}) }
  enclosing = EndianDeclarationExamples::Enclosing.new
  assert_true enclosing.first.is_a?(EndianDeclarationExamples::TemplateLe)
  assert_true enclosing.others[0].is_a?(EndianDeclarationExamples::TemplateLe)
  assert_false enclosing.first.equal?(enclosing.others[0])
  enclosing.first.word = 9
  assert_equal 0, enclosing.others[0].word
end

assert('dual endian schema errors reject conflicting names orders and late mutation') do
  assert_raise(BinData::SchemaError) do
    Class.new(BinData::Record) do
      uint8 :number
      endian :big_and_little
    end
  end
  assert_raise(BinData::SchemaError) { EndianDeclarationExamples::TemplateBe.endian(:little) }
  assert_raise(BinData::SchemaError) { EndianDeclarationExamples::Template.uint8(:late) }
  assert_raise(BinData::SchemaError) { EndianDeclarationExamples::Template.hide(:tag) }
  assert_raise(BinData::SchemaError) { EndianDeclarationExamples::Template.search_prefix(:late) }
  anonymous = Class.new(BinData::Record) { endian :big_and_little }
  anonymous.uint16(:number)
  assert_equal "\x12\x34".b, anonymous.new(:endian => :big, :number => 0x1234).to_binary_s
  assert_equal "\x34\x12".b, anonymous.new(:endian => :little, :number => 0x1234).to_binary_s
end

assert('late named dual endian templates publish variants and reject constant collisions atomically') do
  little = BinData.lookup(:endian_declaration_examples_late_template_le)
  assert_equal EndianDeclarationExamples::LateTemplateLe, little
  assert_equal "\x34\x12".b, little.new(:word => 0x1234).to_binary_s
  original = EndianCollisionExamples::TemplateBe
  assert_raise(BinData::SchemaError) { EndianCollisionExamples::Template.endian(:big_and_little) }
  assert_true original.equal?(EndianCollisionExamples::TemplateBe)
  assert_false EndianCollisionExamples.const_defined?(:TemplateLe, false)
  assert_raise(BinData::SchemaError) { EndianCollisionExamples::Template.new(:endian => :little) }
  assert_equal "\x09".b, original.new(:original => 9).to_binary_s
end

assert('parameter declarations expose inherited immutable accepted names and exclusion pairs') do
  base = Class.new(BinData::Record) do
    mandatory_parameter :required_size
    optional_parameters :first, :second, :third
    default_parameter :scale => 2
    mutually_exclusive_parameters :first, :second, :third
    uint8 :number
  end
  child = Class.new(base) { optional_parameter :extra }
  accepted = child.accepted_parameters
  assert_equal [:required_size], accepted.mandatory
  assert_equal [:first, :second, :third, :extra], accepted.optional
  assert_equal({:scale => 2}, accepted.default)
  assert_equal [[:first, :second], [:first, :third], [:second, :third]], accepted.mutually_exclusive
  assert_equal [:required_size, :first, :second, :third, :extra, :scale], accepted.all
  assert_false base.parameter_names.include?(:extra)
  assert_raise(BinData::SchemaError) { child.new({}, :required_size => 1, :first => 2, :third => 3) }
  assert_equal 4, child.new({}, :required_size => 1, :second => 4).eval_parameter(:second)
  assert_raise(BinData::SchemaError) { accepted.optional(:late) }
  assert_true accepted.optional.frozen?
  assert_true accepted.default.frozen?
  assert_true accepted.mutually_exclusive[0].frozen?
end

assert('parameter exclusions include defaults and validate declaration edge cases') do
  defaulted = Class.new(BinData::String) do
    default_parameters :length => 2
    optional_parameter :read_length
    mutually_exclusive_parameters :length, :read_length
  end
  assert_raise(BinData::SchemaError) { defaulted.new(:read_length => 3) }
  assert_equal 'ab'.b, defaulted.new('ab').to_binary_s
  assert_raise(BinData::SchemaError) { Class.new(BinData::Record).default_parameters(false) }
  assert_raise(BinData::SchemaError) { Class.new(BinData::Record).optional_parameter(:parent) }
  assert_raise(BinData::SchemaError) { Class.new(BinData::Record).mandatory_parameter(:eval_parameter) }
  assert_raise(BinData::SchemaError) { Class.new(BinData::Record).mutually_exclusive_parameters(:same, :same) }
end

assert('parameter evaluation overrides remain local to each expression') do
  klass = Class.new(BinData::Record) do
    default_parameters :scale => 2, :derived => lambda { scale * 3 }, :alias_scale => :scale
  end
  object = klass.new
  expression = object.get_parameter(:derived)
  assert_equal 6, object.eval_parameter(:derived)
  assert_equal 21, object.eval_parameter(:derived, :scale => 7)
  assert_equal 5, object.eval_parameter(:alias_scale, :scale => 5)
  assert_equal 6, object.eval_parameter(:derived)
  assert_true expression.equal?(object.get_parameter(:derived))
  assert_raise(BinData::SchemaError) { object.eval_parameter(:derived, :invalid) }
  assert_raise(BinData::SchemaError) { object.eval_parameter(:unknown) }
end

assert('bound and unbound Method expressions are enabled by the required host capability') do
  assert_true Object.const_defined?(:Method)
  assert_true Object.const_defined?(:UnboundMethod)
  provider = Object.new
  def provider.width; 2; end
  def provider.expected(value); value == 0x1234; end
  klass = Class.new(BinData::Record) do
    string :text, :length => provider.method(:width)
    uint16be :number, :assert => provider.method(:expected)
  end
  assert_equal 'ok'.b + "\x12\x34".b, klass.new(:text => 'ok', :number => 0x1234).to_binary_s
  assert_raise(BinData::EncodeError) { klass.new(:text => 'ok', :number => 1).to_binary_s }
  unbound = Class.new(BinData::Record) do
    uint8 :count
    def text_width; count * 2; end
    def element_default; count + 1; end
    string :text, :length => instance_method(:text_width)
    array :numbers, :type => [:uint8, {:initial_value => instance_method(:element_default)}], :initial_length => 2
  end
  object = unbound.new(:count => 2, :text => 'abcd')
  assert_equal "\x02abcd\x03\x03".b, object.to_binary_s
  assert_equal object.snapshot, unbound.read_exact(object.to_binary_s).snapshot
  assert_raise(BinData::SchemaError) do
    BinData::String.new('ab', :length => unbound.instance_method(:text_width)).to_binary_s
  end
end
