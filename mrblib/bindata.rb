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
    :max_depth => 64,
    :max_seeks => 65_536
  }.freeze

  # Fields name an immutable, reusable type descriptor. Instances own all values.
  class Field
    attr_reader :name, :descriptor

    def initialize(name, descriptor)
      @name, @descriptor = name, descriptor
      freeze
    end

    def kind; @descriptor.kind; end
    def options; @descriptor.options; end
    def bits; @descriptor.bits; end
    def signed; @descriptor.signed; end
    def endian; @descriptor.endian; end
    def type; @descriptor.type; end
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

      def overflow(policy = nil)
        if policy
          raise SchemaError, 'schema is already in use' if @schema_locked
          unless [:raise, :wrap, :saturate].include?(policy)
            raise SchemaError, 'overflow must be :raise, :wrap, or :saturate'
          end
          @overflow = policy
        elsif @overflow
          @overflow
        elsif superclass.respond_to?(:overflow)
          superclass.overflow
        else
          :raise
        end
      end

      # Use the same descriptor factory for fields, array elements and values.
      def field(type, name, options = {})
        add_field(Field.new(name, BinData.type(type, options, :endian => endian, :overflow => overflow)))
      end

      def integer(name, options = {})
        field(:integer, name, options)
      end

      def string(name, options = {}); field(:string, name, options); end
      def stringz(name, options = {}); field(:stringz, name, options); end
      def array(name, options = {}); field(:array, name, options); end
      def rest(name, options = {}); field(:rest, name, options); end
      def count_bytes_remaining(name, options = {}); field(:count_bytes_remaining, name, options); end
      def buffer(name, options = {}); field(:buffer, name, options); end

      def record(name, options = {})
        raise SchemaError, 'record requires a type' unless options.is_a?(Hash) && options[:type]
        field(:record, name, options)
      end

      def method_missing(name, *args, &block)
        type = BinData.lookup(name)
        return super unless type
        raise SchemaError, 'typed fields do not take a block' if block
        unless args.length == 1 || args.length == 2
          raise ArgumentError, 'typed field expects a name and optional options'
        end
        field(type, args[0], args[1] || {})
      end

      def respond_to_missing?(name, include_private = false)
        !!BinData.lookup(name) || super
      end

      def finalize_schema
        return if @schema_locked
        seen = {}
        names = fields.map { |field| field.name }
        fields.each do |field|
          field.descriptor.validate_references(seen, names)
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
    (1..16).each do |width|
      bits = width * 8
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
        field(name, field_name, options)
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
      if source.is_a?(Reader)
        raise ArgumentError, 'an existing Reader already owns its limits' unless options.empty?
        reader, context = source, source.context
      else
        context = Context.new(options)
        reader = Reader.new(source, context)
      end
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
        @type_validations = []
        begin
          self.class.fields.each { |field| @values[field.name] = decode_field(field, reader, context) }
          self.class.fields.each { |field| check_assertion(field, @values[field.name], DecodeError) }
        ensure
          @reading = false
        end
        self.class.fields.each do |field|
          if field.descriptor.computed? && !Codec.values_equal?(@values[field.name], get_field(field))
            raise DecodeError, "#{field.name} does not match its computed value"
          end
        end
        @type_validations.each { |entry| entry[0].check_value(self, entry[1], DecodeError) }
        @type_validations = nil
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
          result[field.name] = snapshot_value(get_field(field), context)
        end
      end
      result
    end

    # Copy materialized values only. Lazy defaults are evaluated independently
    # on the copy; computed fields remain computed rather than being assigned.
    def copy_with_context(context)
      result = nil
      context.record do
        result = self.class.new
        @values.each do |name, value|
          next if find_field(name).descriptor.computed?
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
        context.record do
          context.array(value.length)
          value.map { |item| copy_default(item, context) }
        end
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
      computed = !@reading && field.descriptor.computed?
      if !computed && @values.key?(field.name)
        value = @values[field.name]
        value = field.descriptor.normalize_cached(value, self)
        @values[field.name] = value
        return value
      end
      raise DecodeError, "#{field.name} has not been decoded yet" if @reading
      raise SchemaError, "cyclic value/default for #{field.name}" if @evaluating[field.name]
      @evaluating[field.name] = true
      begin
        if computed
          return field.descriptor.computed_value(self)
        elsif field.options.key?(:initial_value)
          initial = evaluate(field.options[:initial_value])
          @active_context.check_array(initial.length) if @active_context && initial.is_a?(::Array)
          copy_context = default_copy_context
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
      field.descriptor.default(self)
    end

    def set_field(field, value)
      raise ArgumentError, "computed field #{field.name} is read-only" if field.descriptor.computed?
      @values[field.name] = coerce(field, value)
    end

    def coerce(field, value)
      field.descriptor.normalize(value, self)
    end

    def check_assertion(field, value, error_class)
      return unless field.options.key?(:assert)
      expected = field.options[:assert]
      comparison = if value.is_a?(::Array) || value.is_a?(::Hash)
        Context.new(type_context.limits)
      end
      valid = expected.is_a?(Proc) ? instance_exec(value, &expected) : Codec.values_equal?(value, expected, comparison)
      raise error_class, "assertion failed for #{field.name}" unless valid
    end

    def decode_field(field, reader, context)
      field.descriptor.read(self, reader, context)
    end

    def encode_field(field, value, writer, context)
      field.descriptor.write(self, value, writer, context)
    end

    def snapshot_value(value, context)
      if value.is_a?(Record)
        value.snapshot_with_context(context)
      elsif value.is_a?(::Array)
        context.record do
          context.array(value.length)
          value.map { |item| snapshot_value(item, context) }
        end
      elsif value.is_a?(::String)
        value.dup
      else
        value
      end
    end

    # Descriptor evaluation is intentionally limited to its containing value.
    # Broader parent/parameter resolution is tracked independently.
    public

    def evaluate_parameter(expression)
      if expression.is_a?(Symbol)
        self[expression]
      elsif expression.is_a?(Proc)
        instance_exec(&expression)
      else
        expression
      end
    end

    def type_context
      @active_context || Context.new({})
    end

    def active_type_context
      @active_context
    end

    def copy_type_default(value, context = nil)
      copy_default(value, context || default_copy_context)
    end

    def default_copy_context
      limits = if @active_context
        @active_context.limits.merge(:max_depth => @active_context.remaining_depth,
                                     :max_total_elements => @active_context.remaining_elements)
      else
        {}
      end
      Context.new(limits)
    end

    def defer_type_validation(descriptor, value)
      if @reading
        @type_validations << [descriptor, value]
      else
        descriptor.check_value(self, value, DecodeError)
      end
    end
  end
end
