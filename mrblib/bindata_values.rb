# Standalone values use the same descriptors and budgets as record fields.
module BinData
  class Scalar
    class << self
      def type_spec(spec = nil)
        if spec
          @type_spec = spec
        elsif @type_spec
          @type_spec
        elsif superclass.respond_to?(:type_spec)
          superclass.type_spec
        end
      end

      def descriptor(options = {}, defaults = {})
        raise SchemaError, 'Scalar requires a concrete type' unless type_spec
        BinData.type(type_spec, options, defaults)
      end

      def read(source, parameters = {}, limits = {})
        new(parameters).read(source, limits)
      end

      def read_exact(source, parameters = {}, limits = {})
        new(parameters).read_exact(source, limits)
      end
    end

    attr_reader :descriptor

    def initialize(*args)
      raise ArgumentError, 'expected an optional value and parameters Hash' if args.length > 2
      assigned = !args.empty? && !args[0].is_a?(::Hash)
      parameters = assigned ? (args[1] || {}) : (args[0] || {})
      raise ArgumentError, 'parameters must be a Hash' unless parameters.is_a?(::Hash)
      raise ArgumentError, 'a parameters Hash must be the last argument' if !assigned && args.length > 1
      @descriptor = self.class.descriptor(parameters)
      @descriptor.validate_references({}, [])
      clear
      assign(args[0]) if assigned
    end

    def assign(new_value)
      raise ArgumentError, 'computed values are read-only' if @descriptor.options.key?(:value)
      @value = @descriptor.normalize(new_value, self)
      @assigned = @materialized = true
      self
    end

    def value=(new_value); assign(new_value); end

    def value
      computed = @descriptor.options.key?(:value)
      return @value if @materialized && !computed
      raise SchemaError, 'cyclic scalar value/default' if @evaluating
      @evaluating = true
      begin
        result = @descriptor.default(self)
        unless computed
          @value = result
          @materialized = true
        end
        result
      ensure
        @evaluating = false
      end
    end

    def snapshot
      result = value
      result.is_a?(::String) ? result.dup : result
    end

    def clear
      @value = nil
      @assigned = @materialized = @evaluating = false
      self
    end

    def clear?; !@assigned; end

    def read(source, limits = {})
      read_value(source, limits, false)
    end

    def read_exact(source, limits = {})
      raise TypeError, 'read_exact requires a String' unless source.is_a?(::String)
      read_value(source, limits, true)
    end

    def to_binary_s(limits = {})
      context = Context.new(limits)
      writer = Writer.new(context)
      result = value
      check_assertion(result, EncodeError)
      @descriptor.write(self, result, writer, context)
      writer.bytes
    end

    def num_bytes(limits = {}); to_binary_s(limits).bytesize; end

    def write(stream, limits = {})
      raise TypeError, 'write expects a blocking write(bytes) object' unless stream.respond_to?(:write)
      bytes = to_binary_s(limits)
      offset = 0
      while offset < bytes.bytesize
        count = stream.write(bytes.byteslice(offset, bytes.bytesize - offset))
        unless count.is_a?(::Integer) && count > 0 && count <= bytes.bytesize - offset
          raise EncodeError, 'write must make progress and return its byte count'
        end
        offset += count
      end
      self
    end

    def to_i
      result = value
      raise TypeError, 'this scalar does not contain an Integer' unless result.is_a?(::Integer)
      result
    end

    def to_s; value.to_s; end
    def inspect; "#<#{self.class}: #{value.inspect}>"; end
    def ==(other); Codec.values_equal?(value, other.is_a?(Scalar) ? other.value : other); end

    def evaluate_parameter(expression)
      if expression.is_a?(Proc)
        instance_exec(&expression)
      elsif expression.is_a?(Symbol)
        raise SchemaError, 'standalone scalar parameters cannot refer to record fields'
      else
        expression
      end
    end

    def type_context; Context.new({}); end
    def active_type_context; nil; end
    def copy_type_default(value, context = nil)
      value.is_a?(::String) ? value.dup : value
    end
    def defer_type_validation(descriptor, value)
      descriptor.check_value(self, value, DecodeError)
    end

    private

    def read_value(source, limits, exact)
      if source.is_a?(Reader)
        raise ArgumentError, 'an existing Reader already owns its limits' unless limits.empty?
        reader, context = source, source.context
      else
        context = Context.new(limits)
        reader = Reader.new(source, context)
      end
      decoded = @descriptor.read(self, reader, context)
      raise DecodeError, 'trailing bytes after scalar' if exact && reader.offset != source.bytesize
      check_assertion(decoded, DecodeError)
      if @descriptor.options.key?(:value) && !Codec.values_equal?(decoded, value)
        raise DecodeError, 'scalar does not match its computed value'
      end
      @value = decoded
      @assigned = @materialized = true
      self
    end

    def check_assertion(result, error_class)
      return unless @descriptor.options.key?(:assert)
      expected = @descriptor.options[:assert]
      valid = expected.is_a?(Proc) ? instance_exec(result, &expected) : Codec.values_equal?(result, expected)
      raise error_class, 'scalar assertion failed' unless valid
    end
  end

  Record::INTEGER_TYPES.each_key do |name|
    klass = Class.new(Scalar)
    klass.type_spec(name)
    const_set(name.to_s.capitalize, klass)
  end

  class Uint < Scalar
    type_spec :uint
  end

  class Int < Scalar
    type_spec :int
  end

  class String < Scalar
    type_spec :string
  end

  class Stringz < Scalar
    type_spec :stringz
  end
end
