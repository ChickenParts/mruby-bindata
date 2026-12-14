# Shared byte codecs and bounded integer arithmetic.
module BinData
  module Codec
    # Width is schema metadata, so reject excessive work before creating a
    # bigint mask or allocating the wire buffer. Larger formats can compose
    # multiple bounded fields rather than requesting an unbounded shift.
    MAX_INTEGER_BITS = 65_536

    def self.binary(value)
      raise TypeError, 'expected a String of bytes' unless value.is_a?(::String)
      # String#b works with both byte- and character-indexed mruby builds.
      value.b
    end

    def self.values_equal?(left, right, context = nil)
      if left.is_a?(::Integer) && right.is_a?(::Integer)
        # Integer#== in mruby 3.4 can truncate a bigint when comparing it with
        # a native Integer. Decimal conversion preserves every integer limb.
        left.to_s == right.to_s
      elsif left.is_a?(::Array) && right.is_a?(::Array)
        context ||= Context.new({})
        context.record do
          return false unless left.length == right.length
          context.array(left.length)
          left.each_with_index do |value, index|
            return false unless values_equal?(value, right[index], context)
          end
          true
        end
      elsif left.is_a?(::Hash) && right.is_a?(::Hash)
        context ||= Context.new({})
        context.record do
          return false unless left.length == right.length
          context.array(left.length)
          entries = right.to_a
          used = []
          entries.length.times { used << false }
          left.each do |key, value|
            found = false
            entries.each_with_index do |pair, index|
              next if used[index]
              # Bound candidate comparisons too, so differing key orders
              # cannot turn a small element budget into quadratic work.
              context.array(1)
              if values_equal?(key, pair[0], context) && key.eql?(pair[0])
                used[index] = true
                found = true
                return false unless values_equal?(value, pair[1], context)
                break
              end
            end
            return false unless found
          end
          true
        end
      else
        left == right
      end
    end

    def self.validate_integer_width(bits)
      raise TypeError, 'integer width must be an Integer' unless bits.is_a?(::Integer)
      unless bits > 0 && bits <= MAX_INTEGER_BITS && bits % 8 == 0
        raise ArgumentError, "integer width must be a multiple of 8 in 8..#{MAX_INTEGER_BITS} bits"
      end
      bits
    end

    def self.validate_integer_sign(signed)
      unless signed == true || signed == false
        raise TypeError, 'integer signed flag must be true or false'
      end
    end

    def self.validate_integer_order(endian)
      raise TypeError, 'byte order must be a Symbol' unless endian.is_a?(Symbol)
      unless endian == :little || endian == :big
        raise ArgumentError, 'byte order must be :little or :big'
      end
    end

    def self.validate_overflow(overflow)
      unless [:raise, :wrap, :saturate].include?(overflow)
        raise ArgumentError, 'overflow must be :raise, :wrap or :saturate'
      end
      overflow
    end

    def self.check_integer(value, bits, signed)
      normalize_integer(value, bits, signed, :raise)
    end

    def self.negate_integer(magnitude)
      # Unary negation may leave a native minimum represented as a bigint;
      # mruby 3.4 then compares it incorrectly with an ordinary Integer.
      # Decimal parsing chooses the exact native/bigint representation on
      # both INT32 and INT64 builds without mixed-sign bigint subtraction.
      (-magnitude).to_s.to_i
    end

    def self.normalize_integer(value, bits, signed, overflow = :raise)
      validate_integer_width(bits)
      validate_integer_sign(signed)
      validate_overflow(overflow)
      raise TypeError, 'integer fields require an Integer' unless value.is_a?(::Integer)
      # Older mruby versions round some native/bigint comparisons and have
      # different negative-bigint shift semantics. Shift a positive magnitude
      # only; for negatives, abs(value)-1 fits exactly the signed magnitude bits.
      negative = value < 0
      probe = negative ? (-value - 1) : value
      magnitude_bits = signed ? bits - 1 : bits
      # mruby 3.4 can compare a bigint to native zero using only its low word,
      # and shifting past its limb count can underflow an allocation size.
      # Use short positive shifts, stopping as soon as the magnitude is zero.
      fits = false
      if !negative || signed
        shifted = probe
        remaining = magnitude_bits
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
        raise RangeError, "integer is outside #{signed ? 'int' : 'uint'}#{bits}"
      when :saturate
        if negative
          signed ? negate_integer(1 << magnitude_bits) : 0
        else
          (1 << magnitude_bits) - 1
        end
      when :wrap
        # Work only on nonnegative magnitudes: mruby versions differ in how
        # negative bigint shifts and bitwise operations handle their sign.
        mask = (1 << bits) - 1
        wrapped = probe & mask
        # mruby 3.4's bigint AND may retain leading zero limbs, which makes
        # later subtraction compare the limb counts instead of the values.
        # A one-bit shift round trip normalizes that positive representation.
        wrapped = ((wrapped >> 1) << 1) + (wrapped & 1)
        wrapped = mask - wrapped if negative
        if signed && (wrapped & (1 << (bits - 1))) > 0
          negate_integer(mask - wrapped + 1)
        else
          wrapped
        end
      end
    end

    def self.encode_integer(value, bits, signed, endian)
      check_integer(value, bits, signed)
      validate_integer_order(endian)
      negative = value < 0
      value = -value - 1 if negative
      if bits <= 64 && BinData.const_defined?(:Native)
        parts = []
        4.times do |i|
          remaining = bits - 16 * i
          if remaining > 0
            mask = remaining >= 16 ? 0xffff : 0xff
            limb = value & mask
            parts << (negative ? limb ^ mask : limb)
            value >>= 16
          else
            parts << 0
          end
        end
        BinData::Native.encode_integer_parts(parts, bits / 8, endian)
      else
        result = ''.b
        (bits / 8).times do
          byte = value & 0xff
          result << (negative ? byte ^ 0xff : byte).chr.b
          value >>= 8
        end
        endian == :little ? result : result.reverse
      end
    end

    def self.decode_integer(bytes, bits, signed, endian)
      validate_integer_width(bits)
      validate_integer_sign(signed)
      validate_integer_order(endian)
      raise TypeError, 'integer bytes must be a String' unless bytes.is_a?(::String)
      unless bytes.bytesize == bits / 8
        raise ArgumentError, 'integer byte count must equal the field width'
      end
      if bits <= 64 && BinData.const_defined?(:Native)
        parts = BinData::Native.decode_integer_parts(bytes, bits / 8, endian)
        value = 0
        3.downto(0) { |i| value = (value << 16) | parts[i] }
      else
        value = 0
        if endian == :little
          (bytes.bytesize - 1).downto(0) { |i| value = (value << 8) | bytes.getbyte(i) }
        else
          bytes.bytesize.times { |i| value = (value << 8) | bytes.getbyte(i) }
        end
      end
      sign_byte = bytes.getbyte(endian == :little ? bytes.bytesize - 1 : 0)
      if signed && (sign_byte & 0x80) != 0
        # Keep addition/subtraction nonnegative until the final negation:
        # subtracting native one from a negative bigint is broken on some VMs.
        value = negate_integer(((1 << bits) - 1) - value + 1)
      end
      value
    end
  end

end
