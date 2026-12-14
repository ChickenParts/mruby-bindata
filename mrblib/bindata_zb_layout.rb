# Explicit byte padding and alignment. Positions are relative to the root
# cursor's origin; a caller-owned stream may itself begin at a nonzero offset.
module BinData
  module Layout
    CHUNK_BYTES = 4096

    def self.validate_expression(expression, name, minimum = 0)
      return if expression.is_a?(Symbol) || expression.is_a?(Proc)
      unless expression.is_a?(::Integer) && expression >= minimum
        adjective = minimum == 0 ? 'nonnegative' : 'positive'
        raise SchemaError, "#{name} must be a #{adjective} Integer, Symbol, or Proc"
      end
    end

    def self.validate_padding_options(options)
      if options.key?(:pad_byte)
        expression = options[:pad_byte]
        unless expression.is_a?(Symbol) || expression.is_a?(Proc) ||
            (expression.is_a?(::Integer) && expression >= 0 && expression <= 255)
          raise SchemaError, 'pad_byte must be a byte Integer, Symbol, or Proc'
        end
      end
      if options.key?(:verify_padding) && options[:verify_padding] != true && options[:verify_padding] != false
        raise SchemaError, 'verify_padding must be true or false'
      end
    end

    def self.parameter(owner, descriptor, key)
      if descriptor.respond_to?(:layout_parameter)
        descriptor.layout_parameter(owner, key)
      else
        owner.evaluate_parameter(descriptor.options[key])
      end
    end

    def self.number(owner, descriptor, key, error_class, minimum = 0)
      value = parameter(owner, descriptor, key)
      unless value.is_a?(::Integer) && value >= minimum
        adjective = minimum == 0 ? 'nonnegative' : 'positive'
        raise error_class, "#{key} must evaluate to a #{adjective} Integer"
      end
      value
    end

    def self.padding_byte(owner, descriptor, error_class)
      value = descriptor.options.key?(:pad_byte) ? parameter(owner, descriptor, :pad_byte) : 0
      unless value.is_a?(::Integer) && value >= 0 && value <= 255
        raise error_class, 'pad_byte must evaluate to an Integer in 0..255'
      end
      value
    end

    def self.origin_bit(owner)
      owner.respond_to?(:__layout_origin_bit) ? (owner.__layout_origin_bit || 0) : 0
    end

    # Check the entire pad before changing the cursor, then process it in small
    # chunks. Reader's check_count also accounts for already-charged lookahead.
    def self.pad(owner, descriptor, cursor, count, writing)
      error_class = writing ? EncodeError : DecodeError
      unless count.is_a?(::Integer) && count >= 0
        raise error_class, 'padding length must be a nonnegative Integer'
      end
      fill = padding_byte(owner, descriptor, error_class)
      verify = descriptor.options[:verify_padding] == true
      cursor.__send__(:ensure_access)
      cursor.__send__(:check_count, count)
      cursor.align_byte
      cursor.mark_position
      if !writing && !verify
        cursor.skip(count)
      else
        byte = fill.chr.b
        left = count
        while left > 0
          chunk = left > CHUNK_BYTES ? CHUNK_BYTES : left
          expected = byte * chunk
          if writing
            cursor.write(expected)
          elsif cursor.read(chunk) != expected
            raise DecodeError, 'padding does not match pad_byte'
          end
          left -= chunk
        end
      end
      count
    end

    # byte_align is a containing-record layout option, not a global address
    # alignment. A partial starting byte is the record's byte origin; exact bit
    # offsets remain available separately through the traversal's position API.
    def self.align_field(owner, descriptor, cursor, origin_bit, writing)
      return 0 unless descriptor.options.key?(:byte_align)
      boundary = number(owner, descriptor, :byte_align, writing ? EncodeError : DecodeError, 1)
      align(owner, descriptor, cursor, origin_bit, boundary, writing)
    end

    def self.align(owner, descriptor, cursor, origin_bit, boundary, writing)
      relative = cursor.absolute_offset - origin_bit / 8
      raise CursorError, 'cursor precedes its layout origin' if relative < 0
      count = (boundary - relative % boundary) % boundary
      pad(owner, descriptor, cursor, count, writing)
    end

    def self.validate_reference(expression, key, seen, names)
      if expression.is_a?(Symbol) && names.include?(expression) && !seen[expression]
        raise SchemaError, "#{key} must refer to an earlier field"
      end
    end

    def self.validate_owner_reference(expression, key, owner)
      if expression.is_a?(Symbol) && !owner.__can_resolve_parameter_name?(expression)
        raise SchemaError, "unknown #{key} parameter or field #{expression}"
      end
    end

    def self.reject_payload_options(options)
      if options.key?(:initial_value) || options.key?(:value)
        raise SchemaError, 'layout directives do not accept initial_value or value'
      end
    end
  end

  class SkipType < Type
    TARGET_OPTIONS = [:length, :to_abs_offset, :to_rel_offset].freeze

    def initialize(options, defaults = {})
      super(:skip, options, TARGET_OPTIONS + [:pad_byte, :verify_padding])
      selected = TARGET_OPTIONS.select { |key| @options.key?(key) }
      raise SchemaError, 'skip requires exactly one of length, to_abs_offset, or to_rel_offset' unless selected.length == 1
      @target_option = selected[0]
      Layout.validate_expression(@options[@target_option], @target_option)
      Layout.validate_padding_options(@options)
      Layout.reject_payload_options(@options)
      finish
    end

    def validate_references(seen, names)
      super
      Layout.validate_reference(@options[@target_option], @target_option, seen, names)
      Layout.validate_reference(@options[:pad_byte], :pad_byte, seen, names)
    end

    def validate_owner_references(owner)
      super
      Layout.validate_owner_reference(@options[@target_option], @target_option, owner)
      Layout.validate_owner_reference(@options[:pad_byte], :pad_byte, owner)
    end

    def default_value(owner, context = nil); ''.b; end

    def normalize(value, owner)
      value = value.snapshot if value.is_a?(Scalar)
      raise TypeError, 'skip has an empty String value' unless value.is_a?(::String) && value.empty?
      ''.b
    end

    def padding_length(owner, cursor, writing)
      error_class = writing ? EncodeError : DecodeError
      target = Layout.number(owner, self, @target_option, error_class)
      return target if @target_option == :length
      target += Layout.origin_bit(owner) / 8 if @target_option == :to_rel_offset
      count = target - cursor.absolute_offset
      raise error_class, 'skip target precedes the current byte offset' if count < 0
      count
    end

    def read(owner, reader, context)
      Layout.pad(owner, self, reader, padding_length(owner, reader, false), false)
      ''.b
    end

    def write(owner, value, writer, context)
      normalize(value, owner)
      Layout.pad(owner, self, writer, padding_length(owner, writer, true), true)
      nil
    end
  end

  # Align is a local convenience for an explicit padding declaration. Upstream
  # compatibility uses byte_align on a field and ResumeByteAlignment.
  class AlignType < Type
    def initialize(options, defaults = {})
      super(:align, options, [:boundary, :pad_byte, :verify_padding])
      raise SchemaError, 'align requires boundary' unless @options.key?(:boundary)
      Layout.validate_expression(@options[:boundary], :boundary, 1)
      Layout.validate_padding_options(@options)
      Layout.reject_payload_options(@options)
      finish
    end

    def validate_references(seen, names)
      super
      Layout.validate_reference(@options[:boundary], :boundary, seen, names)
      Layout.validate_reference(@options[:pad_byte], :pad_byte, seen, names)
    end

    def validate_owner_references(owner)
      super
      Layout.validate_owner_reference(@options[:boundary], :boundary, owner)
      Layout.validate_owner_reference(@options[:pad_byte], :pad_byte, owner)
    end

    def default_value(owner, context = nil); ''.b; end

    def normalize(value, owner)
      value = value.snapshot if value.is_a?(Scalar)
      raise TypeError, 'align has an empty String value' unless value.is_a?(::String) && value.empty?
      ''.b
    end

    def read(owner, reader, context)
      boundary = Layout.number(owner, self, :boundary, DecodeError, 1)
      Layout.align(owner, self, reader, Layout.origin_bit(owner), boundary, false)
      ''.b
    end

    def write(owner, value, writer, context)
      normalize(value, owner)
      boundary = Layout.number(owner, self, :boundary, EncodeError, 1)
      Layout.align(owner, self, writer, Layout.origin_bit(owner), boundary, true)
      nil
    end
  end

  class ResumeByteAlignmentType < Type
    def initialize(options, defaults = {})
      super(:resume_byte_alignment, options, [])
      Layout.reject_payload_options(@options)
      finish
    end

    def default_value(owner, context = nil); nil; end
    def normalize(value, owner)
      raise TypeError, 'resume_byte_alignment has a nil value' unless value.nil?
      nil
    end
    def read(owner, reader, context)
      reader.align_byte
      reader.mark_position
      nil
    end
    def write(owner, value, writer, context)
      normalize(value, owner)
      writer.align_byte
      writer.mark_position
      nil
    end
  end

  class Skip < Scalar
    type_spec :skip
  end

  class Align < Scalar
    type_spec :align
  end

  class ResumeByteAlignment < Scalar
    type_spec :resume_byte_alignment
  end

  register_descriptor(:skip) { |options, defaults, depth| SkipType.new(options, defaults) }
  register_descriptor(:align) { |options, defaults, depth| AlignType.new(options, defaults) }
  register_descriptor(:resume_byte_alignment) { |options, defaults, depth| ResumeByteAlignmentType.new(options, defaults) }
end
