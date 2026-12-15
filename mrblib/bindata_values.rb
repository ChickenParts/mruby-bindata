# Standalone values use the same descriptors and budgets as record fields.
module BinData
  # Declared scalar parameters belong to the scalar's own lazy scope even when
  # the enclosing record exposes only its plain Ruby value.
  class ParameterizedType < Type
    STANDARD_OPTIONS = [:initial_value, :value, :assert, :onlyif, :hide,
                        :bits, :nbits, :signed, :endian, :bit_order, :overflow,
                        :length, :read_length, :initial_length, :max_length,
                        :type, :exact, :fields, :choices, :selection, :copy_on_change,
                        :read_until, :strict_length, :byte_align, :pad_byte, :verify_padding,
                        :boundary, :to_abs_offset, :to_rel_offset, :transform, :decoded_length,
                        :read_abs_offset, :write_abs_offset, :until_valid, :pattern].freeze
    EXPRESSION_OPTIONS = [:initial_value, :value, :onlyif, :bits, :nbits,
                          :length, :read_length, :initial_length, :max_length, :selection,
                          :byte_align, :pad_byte, :boundary, :to_abs_offset, :to_rel_offset,
                          :transform, :decoded_length, :read_abs_offset, :write_abs_offset].freeze
    SIZE_OPTIONS = [:bits, :nbits, :length, :read_length, :initial_length, :max_length,
                    :byte_align, :pad_byte, :boundary, :to_abs_offset, :to_rel_offset, :decoded_length,
                    :read_abs_offset, :write_abs_offset].freeze

    def initialize(klass, parameters, defaults)
      @scalar_class = klass
      @parameters = parameters.dup.freeze
      merged = klass.prepare_parameters(parameters)
      options = {}
      merged.each do |name, value|
        options[name] = value if STANDARD_OPTIONS.include?(name) || !klass.parameter_names.include?(name)
      end
      # A field's supplied expressions belong to its containing object. Class
      # defaults belong to the scalar instance, where custom parameters live.
      parameters.each do |name, expression|
        if EXPRESSION_OPTIONS.include?(name) && (Expressions.callable?(expression) || expression.is_a?(Symbol))
          options[name] = lambda do
            evaluator = parent || self
            evaluator.evaluate_parameter(expression)
          end
        elsif name == :read_until && Expressions.callable?(expression)
          options[name] = lambda do
            evaluator = parent.parent || parent
            ArrayType::TerminationScope.new(evaluator, index, element, array).evaluate_parameter(expression)
          end
        elsif name == :assert && Expressions.callable?(expression)
          options[name] = lambda do |value|
            evaluator = parent || self
            expression.arity == 0 ? Expressions.evaluate(expression, evaluator) : Expressions.evaluate(expression, evaluator, value)
          end
        end
      end
      inner = BinData.type(klass.type_spec, options, defaults)
      super(inner.kind, merged, klass.parameter_names + inner.options.keys)
      @type = inner
      @bits, @signed, @endian = inner.bits, inner.signed, inner.endian
      finish
    end

    def scope(owner)
      owner.is_a?(@scalar_class) ? owner : @scalar_class.new(@parameters, nil, owner)
    end

    def validate_references(seen, names)
      (SIZE_OPTIONS + [:onlyif, :selection]).each do |key|
        next if @type.kind == :delayed_io && (key == :read_abs_offset || key == :write_abs_offset)
        expression = @parameters[key]
        if expression.is_a?(Symbol) && names.include?(expression) && !seen[expression]
          raise SchemaError, "#{key} must refer to an earlier field"
        end
      end
      local = seen.dup
      @scalar_class.parameter_names.each { |name| local[name] = true }
      @type.validate_references(local, names)
    end
    def validate_owner_references(owner)
      evaluator = owner.is_a?(@scalar_class) && owner.parent ? owner.parent : owner
      SIZE_OPTIONS.each do |key|
        expression = @parameters[key]
        if expression.is_a?(Symbol) && !evaluator.__can_resolve_parameter_name?(expression)
          raise SchemaError, "unknown #{key} parameter or field #{expression}"
        end
      end
      @type.validate_owner_references(scope(owner))
    end
    def default(owner, context = nil); @type.default(scope(owner), context); end
    def normalize(value, owner); @type.normalize(value, scope(owner)); end
    def normalize_cached(value, owner, context = nil); @type.normalize_cached(value, scope(owner), context); end
    def expose(value, owner); @type.expose(value, scope(owner)); end
    def assign(current, value, owner); @type.assign(current, value, scope(owner)); end
    def computed?; @type.computed?; end
    def computed_value(owner); @type.computed_value(scope(owner)); end
    def included?(owner); @type.included?(scope(owner)); end
    def layout_parameter(owner, key); @type.layout_parameter(scope(owner), key); end
    def check_value(owner, value, error_class); @type.check_value(scope(owner), value, error_class); end
    def read(owner, reader, context); @type.read(scope(owner), reader, context); end
    def write(owner, value, writer, context); @type.write(scope(owner), value, writer, context); end
  end

  class Scalar < Base
    extend ParameterDeclarations
    include Parameterized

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
        defaults = descriptor_resolution_defaults(defaults)
        result = if parameter_names.empty?
          BinData.type(type_spec, options, defaults)
        else
          ParameterizedType.new(self, options, defaults)
        end
        lock_parameters!
        result
      end

      def read(source, parameters = {}, limits = {}, &block)
        new(parameters).read(source, limits, &block)
      end

      def read_exact(source, parameters = {}, limits = {}, &block)
        new(parameters).read_exact(source, limits, &block)
      end
    end

    attr_reader :descriptor

    def initialize(*args)
      raise ArgumentError, 'expected an optional value, parameters Hash, and parent' if args.length > 3
      assigned = !args.empty? && !args[0].is_a?(::Hash) && !args[0].nil?
      parameters = assigned ? (args[1] || {}) : (args[0] || {})
      parameters = args[1] || {} if args[0].nil? && args.length > 1
      raise ArgumentError, 'parameters must be a Hash' unless parameters.is_a?(::Hash)
      bound_parent = args.length == 3 ? args[2] : (!assigned && args[0].is_a?(::Hash) ? args[1] : nil)
      if !bound_parent.nil? && !bound_parent.respond_to?(:type_context)
        raise ArgumentError, 'parent must be a data object or parameter scope'
      end
      __bind(bound_parent) unless bound_parent.nil?
      __initialize_parameters(parameters)
      @scalar_parameter_inputs = parameters.dup.freeze
      @scalar_parameters = self.class.prepare_parameters(parameters).freeze
      @descriptor = self.class.descriptor(parameters)
      @descriptor.validate_references({}, [])
      @descriptor.validate_owner_references(self)
      initialize_shared_instance
      initialize_instance
      assign(args[0]) if assigned
    end

    def assign(new_value)
      raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
      @value = @descriptor.assign(@value, new_value, self)
      @assigned = @materialized = true
      self
    end

    def value=(new_value); assign(new_value); end

    def value
      computed = @descriptor.computed?
      if @materialized && !computed
        active = active_type_context
        validation = active ? Context.new(active.limits) : nil
        @value = @descriptor.normalize_cached(@value, self, validation)
        return @descriptor.expose(@value, self)
      end
      raise SchemaError, 'cyclic scalar value/default' if @evaluating
      @evaluating = true
      begin
        result = @descriptor.default(self)
        unless computed
          @value = result
          @materialized = true
        end
        @descriptor.expose(result, self)
      ensure
        @evaluating = false
      end
    end

    def snapshot
      snapshot_with_context(type_context)
    end

    def snapshot_with_context(context)
      with_scalar_context(context) do
        copy_scalar_value(value, context, true)
      end
    end

    def clear
      initialize_instance
      self
    end

    def clear?; !@assigned; end

    def read(source, limits = {}, &block)
      read_value(source, limits, false, &block)
      self
    end

    def read_exact(source, limits = {}, &block)
      raise TypeError, 'read_exact requires a String' unless source.is_a?(::String)
      read_value(source, limits, true, &block)
      self
    end

    def to_binary_s(limits = {}, &block)
      context = Context.new(limits)
      writer = Writer.new(context)
      __write_to_cursor(writer, context, &block)
      writer.bytes
    end

    def num_bytes(limits = {})
      context = Context.new(limits)
      with_scalar_context(context) { checked_num_bytes(do_num_bytes, context) }
    end

    def measure_layout!(limits = {})
      raise SchemaError, 'cannot measure layout during a traversal' unless @layout_origin_bit.nil?
      to_binary_s(limits)
      self
    end

    def write(stream, limits = {}, &block)
      if stream.is_a?(Writer)
        raise ArgumentError, 'an existing Writer already owns its limits' unless limits.empty?
        __write_to_cursor(stream, stream.context, &block)
        return self
      end
      raise TypeError, 'write expects a blocking write(bytes) object' unless stream.respond_to?(:write)
      bytes = to_binary_s(limits, &block)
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

    def write_direct(stream, limits = {}, &block)
      context = Context.new(limits)
      writer = Writer.new(stream, context)
      __write_to_cursor(writer, context, &block)
      writer.align_byte
      self
    end

    def __prototype_descriptor(defaults = {}); @descriptor; end

    def has_parameter?(name)
      (@scalar_parameters && @scalar_parameters.key?(name)) || super
    end

    def get_parameter(name)
      @scalar_parameters && @scalar_parameters.key?(name) ? @scalar_parameters[name] : super
    end

    def eval_parameter(name, overrides = nil)
      return super if self.class.parameter_names.include?(name)
      unless @scalar_parameters && @scalar_parameters.key?(name)
        return nil if ParameterizedType::STANDARD_OPTIONS.include?(name)
        return super
      end
      unless overrides.nil? || overrides.is_a?(::Hash)
        raise SchemaError, 'parameter evaluation overrides must be a Hash'
      end
      __guard_parameter(name) do
        scope = @scalar_parameter_inputs.key?(name) && @parent ? @parent : self
        scope.evaluate_parameter(@scalar_parameters[name], overrides)
      end
    end

    def to_i
      result = value
      raise TypeError, 'this scalar does not contain an Integer' unless result.is_a?(::Integer)
      result
    end

    def to_s; value.to_s; end
    def inspect; "#<#{self.class}: #{value.inspect}>"; end
    def ==(other); Codec.values_equal?(value, other.is_a?(Scalar) ? other.value : other); end

    def evaluate_parameter(expression, overrides = nil)
      super
    end

    def type_context; @active_context || (@parent && @parent.type_context) || Context.new({}); end
    def active_type_context; @active_context || (@parent && @parent.active_type_context); end
    def __layout_origin_bit
      return @layout_origin_bit unless @layout_origin_bit.nil?
      @parent && @parent.respond_to?(:__layout_origin_bit) ? @parent.__layout_origin_bit : 0
    end
    def copy_type_default(value, context = nil)
      copy_scalar_value(value, context || default_copy_context, false)
    end
    def default_copy_context
      active = active_type_context
      active ? Context.new(active.limits.merge(:max_depth => active.remaining_depth, :max_total_elements => active.remaining_elements)) : Context.new({})
    end
    def defer_type_validation(descriptor, value, scope = self)
      if @parent
        @parent.defer_type_validation(descriptor, value, scope)
      else
        DeferredIO.validate(type_context) { descriptor.check_value(scope, value, DecodeError) }
      end
    end

    private

    def initialize_instance
      super
      @value = nil
      @assigned = @materialized = @evaluating = false
    end

    def do_num_bytes
      to_binary_s(type_context.limits).bytesize
    end

    def __write_to_cursor(writer, context, &block)
      with_scalar_layout(writer) do
        with_scalar_context(context) do
          DeferredIO.with_operation(self, writer, :write) do
            result = raw_value
            @descriptor.check_value(self, result, EncodeError)
            Layout.align_field(self, @descriptor, writer, __layout_origin_bit, true)
            @descriptor.write(self, result, writer, context)
            block.call(self) if block
          end
        end
      end
    end

    def with_scalar_layout(cursor)
      previous = @layout_origin_bit
      @layout_origin_bit = cursor.bit_position
      begin
        yield
      ensure
        @layout_origin_bit = previous
      end
    end

    def copy_scalar_value(value, context, snapshot)
      if snapshot && value.respond_to?(:snapshot_with_context)
        value.snapshot_with_context(context)
      elsif !snapshot && value.respond_to?(:copy_with_context)
        value.copy_with_context(context)
      elsif value.is_a?(::Array)
        context.record do
          context.array(value.length)
          value.map { |item| copy_scalar_value(item, context, snapshot) }
        end
      elsif value.is_a?(::Hash)
        result = {}
        context.record do
          value.each { |key, item| result[key] = copy_scalar_value(item, context, snapshot) }
        end
        result
      elsif value.is_a?(::String)
        value.dup
      else
        value
      end
    end

    def raw_value
      result = value
      @descriptor.computed? ? result : @value
    end

    def with_scalar_context(context)
      previous = @active_context
      @active_context = context
      begin
        yield
      ensure
        @active_context = previous
      end
    end

    def read_value(source, limits, exact, &block)
      if source.is_a?(Reader)
        raise ArgumentError, 'an existing Reader already owns its limits' unless limits.empty?
        reader, context = source, source.context
      else
        context = Context.new(limits)
        reader = Reader.new(source, context)
      end
      previous = [@value, @assigned, @materialized, @evaluating]
      success = false
      begin
        with_scalar_layout(reader) do
          with_scalar_context(context) do
            decoded = nil
            DeferredIO.with_operation(self, reader, :read) do
              Layout.align_field(self, @descriptor, reader, __layout_origin_bit, false)
              decoded = @descriptor.read(self, reader, context)
              @value = decoded
              @assigned = @materialized = true
              block.call(self) if block
            end
            raise DecodeError, 'trailing bytes after scalar' if exact && reader.offset != source.bytesize
            @descriptor.check_value(self, decoded, DecodeError)
          end
        end
        success = true
        self
      ensure
        @value, @assigned, @materialized, @evaluating = previous unless success
      end
    end

    def check_assertion(result, error_class)
      return unless @descriptor.options.key?(:assert)
      expected = @descriptor.options[:assert]
      valid = Expressions.callable?(expected) ? Expressions.evaluate(expected, self, result) : Codec.values_equal?(result, expected)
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
