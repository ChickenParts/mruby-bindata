# The schema/record layer is shared by mruby and CRuby. No eval, pack/unpack,
# IO library, or sockets are required. mruby supplies Native from src/.
module BinData
  VERSION = '0.1.0'

  class Error < StandardError; end
  class SchemaError < ArgumentError; end
  class DecodeError < Error; end
  class TruncatedError < DecodeError; end
  class EncodeError < Error; end
  class LimitError < Error; end

  DEFAULT_LIMITS = {
    :max_bytes => 16 * 1024 * 1024,
    :max_array_length => 65_536,
    :max_total_elements => 100_000,
    :max_depth => 64
  }.freeze

  # Registry entries are explicit: namespaces never silently steal a type name.
  @types = {}
  def self.register(name, type)
    unless name.is_a?(Symbol) && type.is_a?(Class) && type < Record
      raise SchemaError, 'register expects a Symbol and a Record subclass'
    end
    if @types[name] && @types[name] != type
      raise SchemaError, "type #{name} is already registered"
    end
    @types[name] = type
    type
  end

  def self.lookup(name)
    @types[name]
  end

  module Codec
    def self.binary(value)
      raise TypeError, 'expected a String of bytes' unless value.is_a?(::String)
      # String#b works with both byte- and character-indexed mruby builds.
      value.b
    end

    def self.check_integer(value, bits, signed)
      raise TypeError, 'integer fields require an Integer' unless value.is_a?(::Integer)
      # Older mruby versions round some native/bigint comparisons and have
      # different negative-bigint shift semantics. Shift a positive magnitude
      # only; for negatives, abs(value)-1 fits exactly the signed magnitude bits.
      negative = value < 0
      probe = negative ? (-value - 1) : value
      fits = (!negative || signed) && (probe >> (signed ? bits - 1 : bits)) == 0
      unless fits
        raise RangeError, "#{value} is outside #{signed ? 'int' : 'uint'}#{bits}"
      end
      value
    end

    def self.encode_integer(value, bits, signed, endian)
      check_integer(value, bits, signed)
      negative = value < 0
      value = -value - 1 if negative
      if BinData.const_defined?(:Native)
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
      if BinData.const_defined?(:Native)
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
      if signed && (value >> (bits - 1)) != 0
        # Form the negative result from a nonnegative signed-range magnitude.
        # Do not add a native negative minimum to a bigint power of two.
        value = -(((1 << bits) - 1) - value) - 1
      end
      value
    end
  end

  # One budget follows the whole operation, including every nested record.
  class Context
    attr_reader :limits, :bytes

    def initialize(options)
      raise ArgumentError, 'limits must be a Hash' unless options.is_a?(Hash)
      @limits = DEFAULT_LIMITS.merge(options)
      @limits.each do |name, value|
        unless DEFAULT_LIMITS.key?(name) && value.is_a?(Integer) && value >= 0
          raise ArgumentError, "invalid limit #{name}"
        end
      end
      @bytes = 0
      @depth = 0
      @elements = 0
    end

    def check_bytes(count)
      unless count.is_a?(Integer) && count >= 0
        raise DecodeError, 'byte length must be a nonnegative Integer'
      end
      if count > @limits[:max_bytes] - @bytes
        raise LimitError, 'max_bytes exceeded'
      end
    end

    def consume_bytes(count)
      check_bytes(count)
      @bytes += count
    end

    def check_array(count)
      unless count.is_a?(Integer) && count >= 0
        raise DecodeError, 'array length must be a nonnegative Integer'
      end
      if count > @limits[:max_array_length] || count > @limits[:max_total_elements] - @elements
        raise LimitError, 'array element budget exceeded'
      end
    end

    def array(count)
      check_array(count)
      @elements += count
    end

    def record
      raise LimitError, 'max_depth exceeded' if @depth >= @limits[:max_depth]
      @depth += 1
      begin
        yield
      ensure
        @depth -= 1
      end
    end
  end

  class Reader
    attr_reader :offset

    def initialize(source, context)
      unless source.is_a?(::String) || source.respond_to?(:read)
        raise TypeError, 'read expects a String or a blocking read(n) object'
      end
      @source = source
      @context = context
      @offset = 0
    end

    def read(count)
      @context.check_bytes(count)
      if @source.is_a?(::String)
        if count > @source.bytesize - @offset
          raise TruncatedError, "need #{count} bytes at offset #{@offset}"
        end
        result = @source.byteslice(@offset, count).b
        @offset += count
        @context.consume_bytes(count)
        return result
      end
      result = ''.b
      while result.bytesize < count
        needed = count - result.bytesize
        chunk = @source.read(needed)
        if chunk.nil? || chunk == ''
          raise TruncatedError, "unexpected EOF at offset #{@offset}"
        end
        unless chunk.is_a?(::String) && chunk.bytesize <= needed
          raise DecodeError, 'read(n) must return at most n bytes'
        end
        result << chunk.b
        @offset += chunk.bytesize
        @context.consume_bytes(chunk.bytesize)
      end
      result
    end
  end

  class Writer
    attr_reader :bytes

    def initialize(context)
      @context = context
      @bytes = ''.b
    end

    def write(bytes)
      @context.consume_bytes(bytes.bytesize)
      @bytes << bytes.b
    end
  end

  # Field descriptions contain only schema metadata, never per-record values.
  class Field
    attr_reader :name, :kind, :bits, :signed, :endian, :options, :type

    def initialize(name, kind, options, endian, bits = nil, signed = false, type = nil)
      @name, @kind, @bits, @signed, @type = name, kind, bits, signed, type
      raise SchemaError, 'field options must be a Hash' unless options.is_a?(Hash)
      @options = options.dup
      allowed = [:initial_value, :value, :assert]
      allowed += [:endian] if kind == :integer
      allowed += [:length, :read_length] if kind == :string
      allowed += [:max_length] if kind == :stringz
      allowed += [:type, :initial_length] if kind == :array
      allowed += [:type] if kind == :record
      @options.each_key do |key|
        raise SchemaError, "unsupported #{kind} option #{key}" unless allowed.include?(key)
      end
      if @options.key?(:initial_value) && @options.key?(:value)
        raise SchemaError, 'initial_value and value are mutually exclusive'
      end
      if [:record, :array].include?(kind) && @options.key?(:value)
        raise SchemaError, 'value is supported only on scalar fields'
      end
      @endian = @options.key?(:endian) ? @options[:endian] : endian
      if kind == :integer && bits > 8 && ![:little, :big].include?(@endian)
        raise SchemaError, 'declare endian :little/:big or use an explicit le/be type'
      end
      @endian ||= :little
      if kind == :integer && ![:little, :big].include?(@endian)
        raise SchemaError, 'endian must be :little or :big'
      end
      if kind == :string
        if @options.key?(:length) == @options.key?(:read_length)
          raise SchemaError, 'string requires exactly one of length or read_length'
        end
      elsif kind == :array
        raise SchemaError, 'array requires type and initial_length' unless @options[:type] && @options.key?(:initial_length)
      elsif kind == :record
        raise SchemaError, 'record requires a Record subclass' unless type.is_a?(Class) && type < Record
      end
      @options.freeze
      freeze
    end
  end

  class Record
    class << self
      def fields
        unless @fields
          if superclass.respond_to?(:fields)
            # Inherited accessors and inherited wire fields must never diverge.
            superclass.finalize_schema
            @fields = superclass.fields.dup
          else
            @fields = []
          end
        end
        @fields
      end

      def endian(order = nil)
        if order
          raise SchemaError, 'schema is already in use' if @schema_locked
          raise SchemaError, 'endian must be :little or :big' unless [:little, :big].include?(order)
          @endian = order
        elsif @endian
          @endian
        elsif superclass.respond_to?(:endian)
          superclass.endian
        end
      end

      def add_field(field)
        raise SchemaError, 'schema is already in use' if @schema_locked
        name = field.name
        valid = name.is_a?(Symbol) && !name.to_s.empty?
        if valid
          name.to_s.bytes.each_with_index do |byte, index|
            letter = (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
            digit = byte >= 48 && byte <= 57
            valid = false unless letter || (index > 0 && digit)
          end
        end
        unless valid
          raise SchemaError, 'field names must be Symbols containing Ruby identifiers'
        end
        if fields.any? { |f| f.name == name } || instance_methods.include?(name) || private_instance_methods.include?(name)
          raise SchemaError, "duplicate or reserved field name #{name}"
        end
        fields << field
        define_method(name) { get_field(field) }
        define_method("#{name}=") { |value| set_field(field, value) }
        field
      end

      def string(name, options = {})
        add_field(Field.new(name, :string, options, endian))
      end

      def stringz(name, options = {})
        add_field(Field.new(name, :stringz, options, endian))
      end

      def record(name, options = {})
        add_field(Field.new(name, :record, options, endian, nil, false, options[:type]))
      end

      def array(name, options = {})
        type = options[:type]
        item = if type.is_a?(Class) && type < Record
          Field.new(:element, :record, {:type => type}, endian, nil, false, type)
        elsif type.is_a?(Symbol) && BinData.lookup(type)
          klass = BinData.lookup(type)
          Field.new(:element, :record, {:type => klass}, endian, nil, false, klass)
        elsif type.is_a?(Symbol) && INTEGER_TYPES[type]
          spec = INTEGER_TYPES[type]
          Field.new(:element, :integer, {}, spec[2] || endian, spec[0], spec[1])
        else
          raise SchemaError, 'array type must be an integer type or Record subclass'
        end
        add_field(Field.new(name, :array, options, endian, nil, false, item))
      end

      def method_missing(name, *args, &block)
        type = BinData.lookup(name)
        return super unless type
        raise SchemaError, 'registered record fields do not take a block' if block
        unless args.length == 1 || args.length == 2
          raise ArgumentError, 'record field expects a name and optional options'
        end
        options = (args[1] || {}).merge(:type => type)
        record(args[0], options)
      end

      def respond_to_missing?(name, include_private = false)
        !!BinData.lookup(name) || super
      end

      def finalize_schema
        return if @schema_locked
        seen = {}
        fields.each do |field|
          [:length, :read_length, :initial_length, :max_length].each do |key|
            next unless field.options.key?(key)
            value = field.options[key]
            if value.is_a?(Symbol)
              raise SchemaError, "#{key} must refer to an earlier field" unless seen[value]
            elsif !value.is_a?(Proc) && !(value.is_a?(Integer) && value >= 0)
              raise SchemaError, "#{key} must be a nonnegative Integer, field Symbol, or Proc"
            end
          end
          seen[field.name] = true
        end
        fields.freeze
        @schema_locked = true
      end

      def read(source, options = {})
        new.read(source, options)
      end

      def read_exact(source, options = {})
        new.read_exact(source, options)
      end
    end

    INTEGER_TYPES = {}
    [8, 16, 32, 64].each do |bits|
      [false, true].each do |signed|
        stem = "#{signed ? 'int' : 'uint'}#{bits}"
        INTEGER_TYPES[stem.to_sym] = [bits, signed, nil]
        if bits > 8
          INTEGER_TYPES["#{stem}le".to_sym] = [bits, signed, :little]
          INTEGER_TYPES["#{stem}be".to_sym] = [bits, signed, :big]
        end
      end
    end
    INTEGER_TYPES.each do |name, spec|
      define_singleton_method(name) do |field_name, options = {}|
        if spec[2] && options.key?(:endian) && options[:endian] != spec[2]
          raise SchemaError, 'explicit integer byte order conflicts with endian option'
        end
        add_field(Field.new(field_name, :integer, options, spec[2] || endian, spec[0], spec[1]))
      end
      spec.freeze
    end
    INTEGER_TYPES.freeze

    def initialize(values = {})
      self.class.finalize_schema
      @values = {}
      @evaluating = {}
      @reading = false
      assign(values)
    end

    def assign(values)
      values = values.snapshot if values.is_a?(Record)
      raise TypeError, 'record values must be a Hash' unless values.is_a?(Hash)
      values.each { |name, value| self[name] = value }
      self
    end

    def [](name)
      get_field(find_field(name))
    end

    def []=(name, value)
      set_field(find_field(name), value)
    end

    def snapshot
      snapshot_with_context(Context.new({}))
    end

    def read(source, options = {})
      context = Context.new(options)
      reader = Reader.new(source, context)
      # Decode into a fresh object, so failed reads do not leave a half-updated record.
      decoded = self.class.new
      decoded.decode_record(reader, context)
      @values = decoded.instance_variable_get(:@values)
      self
    end

    def read_exact(source, options = {})
      raise TypeError, 'read_exact requires a String' unless source.is_a?(::String)
      context = Context.new(options)
      reader = Reader.new(source, context)
      decoded = self.class.new
      decoded.decode_record(reader, context)
      raise DecodeError, 'trailing bytes after record' unless reader.offset == source.bytesize
      @values = decoded.instance_variable_get(:@values)
      self
    end

    def to_binary_s(options = {})
      context = Context.new(options)
      writer = Writer.new(context)
      encode_record(writer, context)
      writer.bytes
    end

    def num_bytes(options = {})
      to_binary_s(options).bytesize
    end

    def write(stream, options = {})
      raise TypeError, 'write expects a blocking write(bytes) object' unless stream.respond_to?(:write)
      bytes = to_binary_s(options)
      offset = 0
      while offset < bytes.bytesize
        count = stream.write(bytes.byteslice(offset, bytes.bytesize - offset))
        unless count.is_a?(Integer) && count > 0 && count <= bytes.bytesize - offset
          raise EncodeError, 'write must make progress and return its byte count'
        end
        offset += count
      end
      self
    end

    def inspect
      "#<#{self.class}: #{snapshot.inspect}>"
    end

    # Internal traversal methods are public so nested records avoid reflection.
    def decode_record(reader, context)
      with_context(context) do
        @reading = true
        begin
          self.class.fields.each { |field| @values[field.name] = decode_field(field, reader, context) }
          self.class.fields.each { |field| check_assertion(field, @values[field.name], DecodeError) }
        ensure
          @reading = false
        end
        self.class.fields.each do |field|
          if field.options.key?(:value) && @values[field.name] != get_field(field)
            raise DecodeError, "#{field.name} does not match its computed value"
          end
        end
      end
      self
    end

    def encode_record(writer, context)
      with_context(context) do
        self.class.fields.each do |field|
          value = get_field(field)
          check_assertion(field, value, EncodeError)
          encode_field(field, value, writer, context)
        end
      end
    end

    def snapshot_with_context(context)
      result = {}
      with_context(context) do
        self.class.fields.each do |field|
          value = get_field(field)
          if value.is_a?(Record)
            value = value.snapshot_with_context(context)
          elsif value.is_a?(::Array)
            context.array(value.length)
            value = value.map do |item|
              if item.is_a?(Record)
                item.snapshot_with_context(context)
              elsif item.is_a?(::String)
                item.dup
              else
                item
              end
            end
          elsif value.is_a?(::String)
            value = value.dup
          end
          result[field.name] = value
        end
      end
      result
    end

    # Copy materialized values only. Lazy defaults are evaluated independently
    # on the copy; computed fields remain computed rather than being assigned.
    def copy_with_context(context)
      result = self.class.new
      context.record do
        @values.each do |name, value|
          next if find_field(name).options.key?(:value)
          result[name] = copy_default(value, context)
        end
      end
      result
    end

    private

    def with_context(context)
      previous = @active_context
      @active_context = context
      begin
        context.record { yield }
      ensure
        @active_context = previous
      end
    end

    def copy_default(value, context)
      if value.is_a?(Record)
        value.copy_with_context(context)
      elsif value.is_a?(::Array)
        context.array(value.length)
        value.map { |item| copy_default(item, context) }
      elsif value.is_a?(::Hash)
        result = {}
        context.record do
          value.each { |key, item| result[key] = copy_default(item, context) }
        end
        result
      elsif value.is_a?(::String)
        value.dup
      else
        value
      end
    end

    def find_field(name)
      name = name.to_sym if name.is_a?(::String)
      field = self.class.fields.find { |f| f.name == name }
      raise ArgumentError, "unknown field #{name}" unless field
      field
    end

    def evaluate(expression)
      expression.is_a?(Proc) ? instance_exec(&expression) : expression
    end

    def length_for(field, key, error_class = DecodeError)
      expression = field.options[key]
      value = expression.is_a?(Symbol) ? self[expression] : evaluate(expression)
      unless value.is_a?(Integer) && value >= 0
        raise error_class, "#{field.name} #{key} must be a nonnegative Integer"
      end
      value
    end

    def get_field(field)
      computed = !@reading && field.options.key?(:value)
      return @values[field.name] if !computed && @values.key?(field.name)
      raise DecodeError, "#{field.name} has not been decoded yet" if @reading
      raise SchemaError, "cyclic value/default for #{field.name}" if @evaluating[field.name]
      @evaluating[field.name] = true
      begin
        if computed
          return coerce(field, evaluate(field.options[:value]))
        elsif field.options.key?(:initial_value)
          initial = evaluate(field.options[:initial_value])
          @active_context.check_array(initial.length) if @active_context && initial.is_a?(::Array)
          copy_context = Context.new(@active_context ? @active_context.limits : {})
          value = coerce(field, copy_default(initial, copy_context))
        else
          value = default_value(field)
        end
        @values[field.name] = value
      ensure
        @evaluating.delete(field.name)
      end
    end

    def default_value(field)
      case field.kind
      when :integer then 0
      when :string, :stringz then ''.b
      when :record then field.type.new
      when :array
        count = length_for(field, :initial_length)
        (@active_context || Context.new({})).check_array(count)
        result = []
        count.times { result << default_value(field.type) }
        result
      end
    end

    def set_field(field, value)
      raise ArgumentError, "computed field #{field.name} is read-only" if field.options.key?(:value)
      @values[field.name] = coerce(field, value)
    end

    def coerce(field, value)
      case field.kind
      when :integer
        Codec.check_integer(value, field.bits, field.signed)
      when :string, :stringz
        Codec.binary(value)
      when :record
        return value if value.is_a?(field.type)
        raise TypeError, "#{field.name} requires #{field.type} or a Hash" unless value.is_a?(Hash)
        field.type.new(value)
      when :array
        raise TypeError, "#{field.name} requires an Array" unless value.is_a?(::Array)
        @active_context.check_array(value.length) if @active_context
        value.map { |item| coerce(field.type, item) }
      end
    end

    def check_assertion(field, value, error_class)
      return unless field.options.key?(:assert)
      expected = field.options[:assert]
      valid = expected.is_a?(Proc) ? instance_exec(value, &expected) : value == expected
      raise error_class, "assertion failed for #{field.name}" unless valid
    end

    def decode_field(field, reader, context)
      case field.kind
      when :integer
        Codec.decode_integer(reader.read(field.bits / 8), field.bits, field.signed, field.endian)
      when :string
        key = field.options.key?(:length) ? :length : :read_length
        reader.read(length_for(field, key))
      when :stringz
        maximum = field.options.key?(:max_length) ? length_for(field, :max_length) : nil
        result = ''.b
        loop do
          if maximum && result.bytesize >= maximum
            raise DecodeError, "#{field.name} has no NUL within max_length"
          end
          byte = reader.read(1)
          break if byte.getbyte(0) == 0
          result << byte
        end
        result
      when :record
        field.type.new.decode_record(reader, context)
      when :array
        count = length_for(field, :initial_length)
        context.array(count)
        result = []
        count.times { result << decode_field(field.type, reader, context) }
        result
      end
    end

    def encode_field(field, value, writer, context)
      case field.kind
      when :integer
        writer.write(Codec.encode_integer(value, field.bits, field.signed, field.endian))
      when :string
        value = Codec.binary(value)
        key = field.options.key?(:length) ? :length : :read_length
        length = length_for(field, key, EncodeError)
        raise EncodeError, "#{field.name} expected #{length} bytes, got #{value.bytesize}" unless value.bytesize == length
        writer.write(value)
      when :stringz
        value = Codec.binary(value)
        raise EncodeError, "#{field.name} contains an embedded NUL" if value.include?("\0")
        if field.options.key?(:max_length) && value.bytesize + 1 > length_for(field, :max_length, EncodeError)
          raise EncodeError, "#{field.name} exceeds max_length including NUL"
        end
        writer.write(value)
        writer.write("\0")
      when :record
        coerce(field, value).encode_record(writer, context)
      when :array
        raise TypeError, "#{field.name} requires an Array" unless value.is_a?(::Array)
        count = length_for(field, :initial_length, EncodeError)
        raise EncodeError, "#{field.name} array count mismatch" unless value.length == count
        context.array(count)
        value.each { |item| encode_field(field.type, item, writer, context) }
      end
    end
  end
end
