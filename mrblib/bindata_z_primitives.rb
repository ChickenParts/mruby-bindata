# Custom scalar codecs share the same descriptors, cursors and operation limits
# as built-in fields. A Primitive keeps its wire fields in a private Record.
module BinData
  # Only the bounded cursor interface is available to a user-defined reader.
  # In particular, the original stream and the operation budget are not exposed.
  class PrimitiveReadIO
    def initialize(reader); @reader = reader; end
    def readbytes(count); @reader.read(count); end
    def read(count = nil); count.nil? ? read_all_bytes : readbytes(count); end
    def read_all_bytes; @reader.read_remaining; end
    def skipbytes(count); @reader.skip(count); self; end
    def seek_to_abs_offset(position); @reader.seek(position); end
    def seek(position, whence = :start); @reader.seek(position, whence); end
    def num_bytes_remaining; @reader.remaining; end
    def remaining; @reader.remaining; end
    def offset; @reader.offset; end
    def absolute_offset; @reader.absolute_offset; end
    def bit_position; @reader.bit_position; end
    def eof?; @reader.eof?; end
    def at_end?; @reader.at_end?; end
    def bounded?; @reader.bounded?; end
    def seekable?; @reader.seekable?; end
    def readbits(width, order = :big); @reader.read_bits(width, order); end
    def reset_read_bits; @reader.align_byte; end
    def bit_offset; @reader.bit_offset; end
  end

  class PrimitiveWriteIO
    def initialize(writer); @writer = writer; end
    def writebytes(bytes); @writer.write(bytes); end
    def write(bytes); writebytes(bytes); end
    def seek_to_abs_offset(position); @writer.seek(position); end
    def seek(position, whence = :start); @writer.seek(position, whence); end
    def remaining; @writer.remaining; end
    def offset; @writer.offset; end
    def absolute_offset; @writer.absolute_offset; end
    def bit_position; @writer.bit_position; end
    def writebits(value, width, order = :big); @writer.write_bits(value, width, order); end
    def flushbits; @writer.align_byte; end
    def flush; flushbits; end
    def bit_offset; @writer.bit_offset; end
  end

  class CustomPrimitiveType < Type
    attr_reader :parameters

    def initialize(klass, parameters, defaults = {})
      raise SchemaError, 'primitive parameters must be a Hash' unless parameters.is_a?(::Hash)
      @parameters = parameters.dup.freeze
      super(:primitive, klass.prepare_parameters(parameters), klass.parameter_names)
      @type = klass
      klass.finalize_schema if klass.respond_to?(:finalize_schema)
      klass.lock_parameters!
      finish
    end

    # Declared custom parameters are expressions, not built-in wire lengths.
    # Their interpretation and validation belongs to the custom codec.
    def validate_references(seen, names)
      [:onlyif, :byte_align, :pad_byte].each do |key|
        expression = @parameters[key]
        if expression.is_a?(Symbol) && names.include?(expression) && !seen[expression]
          raise SchemaError, "#{key} must refer to an earlier field"
        end
      end
    end
    def validate_owner_references(owner)
      evaluator = owner.is_a?(@type) && owner.parent ? owner.parent : owner
      [:byte_align, :pad_byte].each do |key|
        expression = @parameters[key]
        if expression.is_a?(Symbol) && !evaluator.__can_resolve_parameter_name?(expression)
          raise SchemaError, "unknown #{key} parameter or field #{expression}"
        end
      end
    end

    def layout_parameter(owner, key); primitive_object(owner).eval_parameter(key); end

    def default(owner, context = nil)
      with_primitive(owner, context) do |object|
        if @options.key?(:initial_value)
          object.__primitive_normalize(object.eval_parameter(:initial_value))
        elsif @options.key?(:value)
          object.__primitive_normalize(object.eval_parameter(:value))
        else
          object.__primitive_default
        end
      end
    end

    def default_value(owner, context = nil); default(owner, context); end
    def computed_value(owner); default(owner); end

    def included?(owner)
      !@options.key?(:onlyif) || !!primitive_object(owner).eval_parameter(:onlyif)
    end

    def normalize(value, owner)
      with_primitive(owner) { |object| object.__primitive_normalize(value) }
    end

    def normalize_cached(value, owner, context = nil)
      value.is_a?(Scalar) ? normalize(value, owner) : value
    end

    def read(owner, reader, context)
      with_primitive(owner, context, true) do |object|
        object.__primitive_read(reader, context)
      end
    end

    def write(owner, value, writer, context)
      with_primitive(owner, context) do |object|
        object.__primitive_write(value, writer, context)
      end
    end

    def check_value(owner, value, error_class)
      return unless @options.key?(:assert) || @options.key?(:value)
      with_primitive(owner) do |object|
        object.__primitive_normalize(value) unless object.equal?(owner)
        object.__primitive_accept_value(value)
        if @options.key?(:assert)
          expression = @options[:assert]
          evaluator = @parameters.key?(:assert) && object.parent ? object.parent : object
          valid = if Expressions.callable?(expression)
            expected = expression.arity == 0 ? Expressions.evaluate(expression, evaluator) : Expressions.evaluate(expression, evaluator, value)
            expected == true || (expected != false && !expected.nil? && Codec.values_equal?(value, expected))
          else
            Codec.values_equal?(value, expression)
          end
          raise error_class, 'primitive assertion failed' unless valid
        end
        if @options.key?(:value)
          expected = object.__primitive_normalize(object.eval_parameter(:value))
          unless Codec.values_equal?(value, expected)
            raise error_class, 'primitive does not match its computed value'
          end
        end
      end
    end

    private

    def primitive_object(owner, fresh = false)
      if !fresh && owner.is_a?(@type) && owner.descriptor.equal?(self)
        owner
      else
        @type.new(@parameters).__bind(owner)
      end
    end

    def with_primitive(owner, context = nil, fresh = false)
      context ||= owner.type_context
      object = primitive_object(owner, fresh)
      object.__with_primitive_context(context) { yield object }
    end
  end

  class BasePrimitive < Scalar
    optional_parameter :initial_value, :value, :assert, :onlyif, :hide,
      :byte_align, :pad_byte, :verify_padding

    class << self
      def descriptor(parameters = {}, defaults = {})
        CustomPrimitiveType.new(self, parameters, defaults)
      end
    end

    def __write_to_cursor(writer, context, &block)
      with_scalar_layout(writer) do
        __with_primitive_context(context) do
          DeferredIO.with_operation(self, writer, :write) do
            result = value
            @descriptor.check_value(self, result, EncodeError)
            Layout.align_field(self, @descriptor, writer, __layout_origin_bit, true)
            __primitive_write(result, writer, context)
            block.call(self) if block
          end
        end
      end
    end
    private :__write_to_cursor

    # These entry points allow descriptors to run hooks without starting a new
    # operation or bypassing a buffer's boundary. They are internal APIs.
    def __with_primitive_context(context)
      return yield if @active_context.equal?(context)
      previous = @active_context
      @active_context = context
      begin
        context.record { yield }
      ensure
        @active_context = previous
      end
    end

    def __primitive_default
      __primitive_copy_value(sensible_default)
    end

    def __primitive_normalize(new_value)
      __primitive_copy_value(new_value)
    end

    def __primitive_read(reader, context)
      __primitive_copy_value(read_and_return_value(PrimitiveReadIO.new(reader)))
    end

    def __primitive_write(new_value, writer, context)
      bytes = value_to_binary_string(__primitive_copy_value(new_value))
      raise EncodeError, 'value_to_binary_string must return a String' unless bytes.is_a?(::String)
      context.check_bytes(bytes.bytesize)
      PrimitiveWriteIO.new(writer).writebytes(bytes)
    end

    def __primitive_accept_value(new_value)
      @value = __primitive_copy_value(new_value)
      @assigned = @materialized = true
      self
    end

    def __primitive_adopt(other)
      # User hook state belongs to the successful candidate as well as its
      # returned value. Runtime ownership and active traversal state stay here.
      retained = [:@value, :@assigned, :@materialized, :@evaluating,
                  :@active_context, :@layout_origin_bit, :@parent, :@index,
                  :@parameter_evaluating, :@descriptor, :@primitive_storage]
      other.instance_variables.each do |name|
        instance_variable_set(name, other.instance_variable_get(name)) unless retained.include?(name)
      end
      __primitive_accept_value(other.instance_variable_get(:@value))
    end

    def <=>(other)
      value <=> (other.is_a?(Scalar) ? other.value : other)
    end

    def eql?(other)
      value.eql?(other.is_a?(Scalar) ? other.value : other)
    end

    def hash; value.hash; end

    def coerce(other)
      result = value
      raise TypeError, 'this primitive does not contain a number' unless result.is_a?(::Numeric)
      [other, result]
    end

    def method_missing(name, *args, &block)
      if args.empty? && !block && self.class.parameter_names.include?(name)
        return eval_parameter(name)
      end
      if args.empty? && !block && parent && parent.respond_to?(name)
        return parent.__send__(name)
      end
      return super if @evaluating
      result = value
      return result.__send__(name, *args, &block) if result.respond_to?(name)
      super
    end

    def respond_to_missing?(name, include_private = false)
      return true if self.class.parameter_names.include?(name) || super
      !@evaluating && value.respond_to?(name, include_private)
    end

    private

    def __primitive_copy_value(new_value)
      new_value = new_value.snapshot if new_value.is_a?(Scalar)
      raise ArgumentError, 'a primitive cannot contain nil' if new_value.nil?
      copy_type_default(new_value)
    end

    def read_value(source, limits, exact, &block)
      if source.is_a?(Reader)
        raise ArgumentError, 'an existing Reader already owns its limits' unless limits.empty?
        reader, context = source, source.context
      else
        context = Context.new(limits)
        reader = Reader.new(source, context)
      end
      # Keep old hook state as well as private wire fields. A callback sees the
      # original receiver with the staged result; any failure restores it.
      previous = {}
      instance_variables.each { |name| previous[name] = instance_variable_get(name) }
      success = false
      candidate = new.__bind(parent, index)
      begin
        with_scalar_layout(reader) do
          __with_primitive_context(context) do
            DeferredIO.with_operation(self, reader, :read) do
              candidate.__send__(:with_scalar_layout, reader) do
                candidate.__send__(:with_scalar_context, context) do
                  Layout.align_field(candidate, candidate.descriptor, reader, candidate.__layout_origin_bit, false)
                  candidate.__primitive_accept_value(candidate.__primitive_read(reader, context))
                end
              end
              __primitive_adopt(candidate)
              block.call(self) if block
            end
            if exact && reader.offset != source.bytesize
              raise DecodeError, 'trailing bytes after primitive'
            end
            @descriptor.check_value(self, @value, DecodeError)
          end
        end
        success = true
        self
      ensure
        unless success
          instance_variables.each { |name| remove_instance_variable(name) unless previous.key?(name) }
          previous.each { |name, value| instance_variable_set(name, value) }
        end
      end
    end

    def sensible_default; raise NotImplementedError, 'implement sensible_default'; end
    def read_and_return_value(io); raise NotImplementedError, 'implement read_and_return_value'; end
    def value_to_binary_string(value); raise NotImplementedError, 'implement value_to_binary_string'; end
  end

  # Parameter expressions in private fields use the public primitive object,
  # so they can refer to custom helpers and parameters as well as wire fields.
  class PrimitiveStorage < Record
    attr_accessor :primitive_owner

    def evaluate_parameter(expression, overrides = nil)
      @primitive_owner ? @primitive_owner.evaluate_parameter(expression, overrides) : super
    end

    def type_context
      @active_context || (@primitive_owner ? @primitive_owner.type_context : super)
    end

    def active_type_context
      @active_context || (@primitive_owner && @primitive_owner.active_type_context)
    end

    def default_copy_context
      context = active_type_context
      limits = context ? context.limits.merge(:max_depth => context.remaining_depth,
                                             :max_total_elements => context.remaining_elements) : {}
      Context.new(limits)
    end

    private

    # The public Primitive is a scalar. Its containing field starts at the
    # first wire access, after any implicit byte or bit-order alignment.
    def mark_layout_origin(cursor); end
  end

  class Primitive < BasePrimitive
    class << self
      def storage_class
        return @storage_class if @storage_class
        base = superclass.respond_to?(:storage_class) ? superclass.storage_class : PrimitiveStorage
        @storage_class = Class.new(base)
        @storage_class.__set_type_namespace(type_namespace)
        @storage_class.search_namespace(*search_namespace)
        @storage_class.search_prefix(*search_prefix)
        @storage_class
      end

      def fields; storage_class.fields; end
      def finalize_schema; storage_class.finalize_schema; end
      def endian(order = nil); storage_class.endian(order); end
      def overflow(policy = nil); storage_class.overflow(policy); end
      def hide(*names); storage_class.hide(*names); end
      def hidden_fields; storage_class.hidden_fields; end

      def mandatory_parameters(*names)
        result = super
        storage_class.mandatory_parameters(*names) unless names.empty?
        result
      end
      alias mandatory_parameter mandatory_parameters

      def optional_parameters(*names)
        result = super
        storage_class.optional_parameters(*names) unless names.empty?
        result
      end
      alias optional_parameter optional_parameters

      def default_parameters(parameters = nil)
        result = super
        storage_class.default_parameters(parameters) if parameters
        result
      end
      alias default_parameter default_parameters

      def field(type, name = nil, options = {}, &block)
        if storage_class.fields.empty?
          storage_class.search_namespace(*search_namespace)
          storage_class.search_prefix(*search_prefix)
        end
        if name.is_a?(::Hash)
          raise ArgumentError, 'unnamed primitive field options supplied twice' unless options.empty?
          name, options = nil, name
        end
        if name && (instance_methods.include?(name) || private_instance_methods.include?(name))
          raise SchemaError, "duplicate or reserved primitive field name #{name}"
        end
        result = storage_class.field(type, name, options, &block)
        define_field_accessors(name) if name
        result
      end

      def skip(name = nil, options = {}, &block); field(:skip, name, options, &block); end

      def method_missing(name, *args, &block)
        return super unless BinData.known_type?(name, type_resolution_defaults)
        raise ArgumentError, 'primitive field expects an optional name and options' if args.length > 2
        field(name, args[0], args[1] || {}, &block)
      end

      def respond_to_missing?(name, include_private = false)
        BinData.known_type?(name, type_resolution_defaults) || super
      end

      private

      def define_field_accessors(name)
        define_method(name) { __primitive_storage[name] }
        define_method("#{name}=") { |new_value| __primitive_storage[name] = new_value }
      end
    end

    def evaluate_parameter(expression, overrides = nil)
      if !overrides && expression.is_a?(Symbol) && self.class.fields.any? { |field| field.name == expression }
        __primitive_storage[expression]
      else
        super
      end
    end

    def __primitive_normalize(new_value)
      new_value = __primitive_copy_value(new_value)
      set(new_value)
      __primitive_copy_value(get)
    end

    def __primitive_read(reader, context)
      __primitive_storage.decode_record(reader, context)
      __primitive_copy_value(get)
    end

    def __primitive_write(new_value, writer, context)
      __primitive_normalize(new_value)
      __primitive_storage.encode_record(writer, context)
    end

    def __primitive_adopt(other)
      super
      @primitive_storage = other.instance_variable_get(:@primitive_storage)
      if @primitive_storage
        @primitive_storage.primitive_owner = self
        @primitive_storage.__bind(self)
      end
      self
    end

    private

    def initialize_instance
      super
      @primitive_storage = nil
    end

    def __primitive_storage
      return @primitive_storage if @primitive_storage
      parameters = {}
      self.class.storage_class.parameter_names.each do |name|
        parameters[name] = @descriptor.options[name] if @descriptor.options.key?(name)
      end
      @primitive_storage = self.class.storage_class.new({}, parameters).__bind(self)
      @primitive_storage.primitive_owner = self
      @primitive_storage
    end

    def sensible_default; get; end
    def get; raise NotImplementedError, 'implement get'; end
    def set(value); raise NotImplementedError, 'implement set'; end
  end
end
