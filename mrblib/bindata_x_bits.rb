# Bit-aligned integers share the ordinary integer overflow contract while
# retaining independent, explicit intra-byte order.
module BinData
  module BitCodec
    MAX_BITS = Codec::MAX_INTEGER_BITS
    DYNAMIC_TYPES = {
      :bitfield => [nil, nil, nil].freeze,
      :bit => [nil, false, nil].freeze, :sbit => [nil, true, nil].freeze,
      :bit_le => [nil, false, :little].freeze, :bit_be => [nil, false, :big].freeze,
      :sbit_le => [nil, true, :little].freeze, :sbit_be => [nil, true, :big].freeze
    }.freeze

    def self.validate_width(bits)
      raise TypeError, 'bit width must be an Integer' unless bits.is_a?(::Integer)
      unless bits > 0 && bits <= MAX_BITS
        raise ArgumentError, "bit width must be in 1..#{MAX_BITS}"
      end
      bits
    end

    def self.validate_order(order)
      raise TypeError, 'bit order must be a Symbol' unless order.is_a?(Symbol)
      unless order == :big || order == :little
        raise ArgumentError, 'bit order must be :big or :little'
      end
      order
    end

    def self.normalize(value, bits, signed, overflow)
      validate_width(bits)
      Codec.validate_integer_sign(signed)
      Codec.validate_overflow(overflow)
      raise TypeError, 'bit fields require an Integer' unless value.is_a?(::Integer)
      negative = value < 0
      probe = negative ? (-value - 1) : value
      magnitude_bits = signed ? bits - 1 : bits
      fits = false
      if !negative || signed
        shifted = probe
        remaining = magnitude_bits
        # Small positive shifts avoid oversized-shift bugs in older mruby.
        while remaining > 0 && shifted > 0
          step = remaining > 16 ? 16 : remaining
          shifted >>= step
          remaining -= step
        end
        fits = !(shifted > 0)
      end
      return negative ? value.to_s.to_i : value if fits
      case overflow
      when :raise
        raise RangeError, "integer is outside #{signed ? 'sbit' : 'bit'}#{bits}"
      when :saturate
        if negative
          signed ? Codec.negate_integer(1 << magnitude_bits) : 0
        else
          (1 << magnitude_bits) - 1
        end
      when :wrap
        mask = (1 << bits) - 1
        wrapped = probe & mask
        # Canonicalize leading zero limbs left by mruby 3.4 bigint AND.
        wrapped = ((wrapped >> 1) << 1) + (wrapped & 1)
        wrapped = mask - wrapped if negative
        signed_value(wrapped, bits, signed)
      end
    end

    def self.signed_value(value, bits, signed)
      if signed && (value & (1 << (bits - 1))) > 0
        Codec.negate_integer(((1 << bits) - 1) - value + 1)
      else
        value
      end
    end

    def self.unsigned_value(value, bits)
      value < 0 ? ((1 << bits) - 1) - (-value - 1) : value
    end

    # Parse names without requiring mruby-regexp or evaluating generated Ruby.
    # The optional suffix selects bit order, never a record's byte endian.
    def self.type_spec(name)
      return DYNAMIC_TYPES[name] if DYNAMIC_TYPES.key?(name)
      text = name.to_s
      signed = text.byteslice(0, 4) == 'sbit'
      prefix = signed ? 4 : 3
      return nil unless signed || text.byteslice(0, 3) == 'bit'
      order = nil
      ending = text.bytesize - 2
      suffix = ending >= prefix ? text.byteslice(ending, 2) : nil
      if suffix == 'le' || suffix == 'be'
        order = suffix == 'le' ? :little : :big
        text = text.byteslice(0, ending)
      end
      return nil if text.bytesize <= prefix
      width = 0
      index = prefix
      while index < text.bytesize
        digit = text.getbyte(index) - 48
        return nil if digit < 0 || digit > 9
        # Saturate the parser itself so an enormous name cannot allocate a
        # bigint merely to discover that its requested width is unsupported.
        width = width * 10 + digit if width <= MAX_BITS
        index += 1
      end
      [width, signed, order]
    end
  end

  class BitType < Type
    attr_reader :bit_order, :overflow

    def initialize(options, defaults = {}, spec = nil)
      super(:bit, options, [:bits, :nbits, :signed, :bit_order, :endian, :overflow])
      if @options.key?(:bits) && @options.key?(:nbits)
        raise SchemaError, 'specify only one of bits or nbits'
      end
      expression = @options.key?(:nbits) ? @options[:nbits] : @options[:bits]
      @bits = spec && spec[0] ? spec[0] : expression
      explicit_signed = spec && spec[1]
      @signed = @options.key?(:signed) ? @options[:signed] : (explicit_signed || false)
      order = @options.key?(:bit_order) ? @options[:bit_order] : @options[:endian]
      @bit_order = if @options.key?(:bit_order) || @options.key?(:endian)
        order
      else
        (spec && spec[2]) || :big
      end
      @endian = @bit_order
      @overflow = @options.key?(:overflow) ? @options[:overflow] : (defaults[:overflow] || :raise)
      if spec && spec[0] && (@options.key?(:nbits) || @options.key?(:bits)) && !Codec.values_equal?(expression, spec[0])
        raise SchemaError, 'bit width conflicts with the explicit type'
      end
      if spec && !spec[1].nil? && @options.key?(:signed) && @options[:signed] != spec[1]
        raise SchemaError, 'signed conflicts with the explicit bit type'
      end
      if (@options.key?(:bit_order) && @options.key?(:endian) && @options[:bit_order] != @options[:endian]) ||
          (spec && spec[2] && order && order != spec[2])
        raise SchemaError, 'bit order conflicts with the explicit type'
      end
      begin
        BitCodec.validate_width(@bits) unless @bits.is_a?(Symbol) || Expressions.callable?(@bits)
        Codec.validate_integer_sign(@signed)
        BitCodec.validate_order(@bit_order)
        Codec.validate_overflow(@overflow)
      rescue TypeError, ArgumentError => error
        raise SchemaError, error.message
      end
      finish
    end

    def width(owner, error_class = EncodeError)
      result = owner.evaluate_parameter(@bits)
      begin
        BitCodec.validate_width(result)
      rescue TypeError, ArgumentError => error
        raise error_class, error.message
      end
      result
    end

    def default_value(owner, context = nil)
      width(owner)
      0
    end

    def normalize(value, owner)
      normalize_width(value, width(owner))
    end

    def normalize_cached(value, owner, context = nil)
      normalize(value, owner)
    end

    def read(owner, reader, context)
      count = width(owner, DecodeError)
      BitCodec.signed_value(reader.read_bits(count, @bit_order), count, @signed)
    end

    def write(owner, value, writer, context)
      count = width(owner)
      result = normalize_width(value, count)
      writer.write_bits(BitCodec.unsigned_value(result, count), count, @bit_order)
    end

    protected

    def normalize_width(value, count)
      value = value.snapshot if value.is_a?(Scalar)
      BitCodec.normalize(value, count, @signed, @overflow)
    end
  end

  [:bit, :sbit, :bitfield, :bit_le, :bit_be, :sbit_le, :sbit_be].each do |name|
    register_descriptor(name) do |options, defaults, depth|
      BitType.new(options, defaults, BitCodec.type_spec(name))
    end
  end
  register_type_matcher do |name, options, defaults, depth|
    spec = BitCodec.type_spec(name)
    spec ? BitType.new(options, defaults, spec) : nil
  end

  # Scalar classes are generated lazily, so the full bounded width range is
  # available without creating tens of thousands of classes at VM startup.
  module BitValueFactory
    def const_missing(name)
      text = name.to_s
      symbol = text.downcase.to_sym
      spec = BitCodec.type_spec(symbol)
      if spec && spec[0] && (text.byteslice(0, 3) == 'Bit' || text.byteslice(0, 4) == 'Sbit')
        begin
          BitCodec.validate_width(spec[0])
        rescue TypeError, ArgumentError => error
          raise SchemaError, error.message
        end
        klass = Class.new(Scalar)
        klass.type_spec(symbol)
        return const_set(name, klass)
      end
      super
    end
  end
  extend BitValueFactory

  {
    :Bit => :bit, :BitLe => :bit_le, :BitBe => :bit_be,
    :Sbit => :sbit, :SbitLe => :sbit_le, :SbitBe => :sbit_be
  }.each do |name, spec|
    klass = Class.new(Scalar)
    klass.type_spec(spec)
    const_set(name, klass)
  end
end
