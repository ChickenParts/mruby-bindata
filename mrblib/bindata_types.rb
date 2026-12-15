# Immutable type descriptors shared by record fields, arrays and scalar values.
module BinData
  class UnRegisteredTypeError < SchemaError; end

  # Namespace names are normalized without requiring mruby-regexp. A registry
  # never silently replaces a different type with the same normalized name.
  class Registry
    def self.underscore_name(value)
      text = value.is_a?(Module) ? value.name : value.to_s
      raise SchemaError, 'an anonymous namespace has no type name' unless text
      bytes, result, index = text.bytes, '', 0
      while index < bytes.length
        byte = bytes[index]
        if byte == 58 && bytes[index + 1] == 58
          result << '_' unless result.empty? || result.getbyte(result.bytesize - 1) == 95
          index += 2
          next
        end
        upper = byte >= 65 && byte <= 90
        previous = index > 0 ? bytes[index - 1] : nil
        following = bytes[index + 1]
        if upper && previous && previous != 95 && previous != 58 &&
            ((previous >= 97 && previous <= 122) || (previous >= 48 && previous <= 57) ||
             (previous >= 65 && previous <= 90 && following && following >= 97 && following <= 122))
          result << '_'
        end
        result << (upper ? byte + 32 : (byte == 45 ? 95 : byte)).chr
        index += 1
      end
      result
    end

    def underscore_name(value); self.class.underscore_name(value); end

    def initialize(builtins = false)
      @types, @builtins = {}, builtins
    end

    def register(namespace, name, type)
      validate_registration(namespace, name, type)
      key = full_name(namespace, name)
      @types[key] = type
      type
    end

    def validate_registration(namespace, name, type)
      key = full_name(namespace, name)
      raise SchemaError, 'a registered type needs a name' if key.empty?
      existing = @types[key]
      if existing && !existing.equal?(type)
        raise SchemaError, "type #{key} is already registered"
      end
      type
    end

    def unregister(namespace, name)
      @types.delete(full_name(namespace, name))
    end

    def lookup(namespace, name, hints = {})
      BinData.refresh_type_classes if @builtins
      result = find(namespace, name, hints)
      raise UnRegisteredTypeError, "unknown type #{name}" unless result
      result
    end

    def find(namespace, name, hints = {})
      raise SchemaError, 'type lookup hints must be a Hash' unless hints.is_a?(::Hash)
      text = underscore_name(name)
      candidates = names_for(text, hints[:endian])
      if @builtins
        builtin = candidates.dup
        builtin.reverse! if numeric_name?(text)
        builtin.each do |candidate|
          value = @types["bin_data_#{candidate}"]
          return value if value && BinData.builtin_type_name?(candidate.to_sym)
        end
      end
      prefixes = hints[:search_prefix] || []
      prefixes = [prefixes] unless prefixes.is_a?(::Array)
      prefixes.each do |prefix|
        prefixed = names_for("#{underscore_name(prefix)}_#{text}", hints[:endian])
        value = find_in_namespaces(namespace, prefixed, hints[:search_namespace])
        return value if value
        prefixed.each do |candidate|
          suffix, matches = "_#{candidate}", []
          @types.each do |registered, type|
            if registered == candidate || registered.byteslice(-suffix.bytesize, suffix.bytesize) == suffix
              matches << type unless matches.any? { |other| other.equal?(type) }
            end
          end
          raise SchemaError, "ambiguous type prefix #{prefix} for #{name}" if matches.length > 1
          return matches[0] unless matches.empty?
        end
      end
      find_in_namespaces(namespace, candidates, hints[:search_namespace])
    end

    private

    def full_name(namespace, name)
      prefix = namespace.nil? ? '' : underscore_name(namespace)
      suffix = underscore_name(name)
      prefix.empty? ? suffix : "#{prefix}_#{suffix}"
    end

    def names_for(name, endian)
      result = [name]
      if endian == :big || endian == :little
        suffix = endian == :big ? 'be' : 'le'
        result << "#{name}#{numeric_name?(name) ? '' : '_'}#{suffix}"
      end
      result
    end

    def numeric_name?(name)
      prefix = if name.byteslice(0, 4) == 'uint'
        4
      elsif name.byteslice(0, 3) == 'int'
        3
      elsif name.byteslice(0, 5) == 'float'
        5
      else
        return false
      end
      digits = name.byteslice(prefix, name.bytesize - prefix)
      !digits.empty? && digits.bytes.all? { |byte| byte >= 48 && byte <= 57 }
    end

    def find_in_namespaces(namespace, names, search_namespaces)
      raw = namespace.is_a?(Module) ? namespace.name : namespace.to_s
      parts = (raw || '').split('::')
      levels = []
      until parts.empty?
        levels << parts.join('::')
        parts.pop
      end
      levels << ''
      searches = search_namespaces || []
      searches = [searches] unless searches.is_a?(::Array)
      levels.each do |level|
        scopes = [level]
        searches.each do |extra|
          extra = extra.is_a?(Module) ? extra.name : extra.to_s
          raise SchemaError, 'an anonymous namespace cannot be searched' unless extra
          scopes << (level.empty? || extra.byteslice(0, 2) == '::' ? extra : "#{level}::#{extra}")
        end
        scopes.each do |scope|
          names.each do |name|
            value = @types[full_name(scope, name)]
            return value if value
          end
        end
      end
      nil
    end
  end

  RegisteredClasses = Registry.new(true)
  @type_classes = []
  @automatic_type_names = {}
  @rejected_type_classes = {}
  @descriptor_builders = {}
  @type_matchers = []
  BUILTIN_TYPES = [:integer, :uint, :int, :string, :stringz, :array, :record, :rest, :buffer, :count_bytes_remaining].freeze

  def self.track_type_class(klass)
    register_type_class(klass)
    @type_classes << klass unless @type_classes.include?(klass)
    klass
  end

  def self.register_type_class(klass)
    return if klass.respond_to?(:abstract_endian_schema?) && klass.abstract_endian_schema?
    name = klass.name
    return if !name || name.empty? || @automatic_type_names[klass] == name
    RegisteredClasses.register('', name, klass)
    @automatic_type_names[klass] = name
  end

  def self.refresh_type_classes
    return if @refreshing_type_classes
    @refreshing_type_classes = true
    begin
      @type_classes.each do |klass|
        next if @rejected_type_classes[klass]
        klass.__publish_endian_variants if klass.respond_to?(:__publish_endian_variants)
        begin
          register_type_class(klass)
        rescue SchemaError => error
          @rejected_type_classes[klass] = error
          raise error
        end
      end
    ensure
      @refreshing_type_classes = false
    end
  end

  def self.unregister_type_class(klass)
    name = @automatic_type_names[klass]
    RegisteredClasses.unregister('', name) if name
  end

  def self.builtin_type_name?(name)
    return true if @descriptor_builders[name] || Record::INTEGER_TYPES[name] || BUILTIN_TYPES.include?(name)
    @type_matchers.each do |matcher|
      begin
        return true if matcher.call(name, {}, {}, 0)
      rescue SchemaError
        return true
      end
    end
    false
  end

  def self.register_descriptor(name, &builder)
    raise SchemaError, 'descriptor registration requires a Symbol and block' unless name.is_a?(Symbol) && builder
    name = Registry.underscore_name(name).to_sym
    if RegisteredClasses.find('', name) || @descriptor_builders[name] || Record::INTEGER_TYPES[name] || BUILTIN_TYPES.include?(name)
      raise SchemaError, "type #{name} is already registered"
    end
    @descriptor_builders[name] = builder
  end

  def self.register_type_matcher(&matcher)
    raise SchemaError, 'type matcher requires a block' unless matcher
    @type_matchers << matcher
  end

  def self.known_type?(name, defaults = {})
    name = Registry.underscore_name(name).to_sym
    builtin_type_name?(name) || !lookup(name, defaults).nil?
  end

  def self.register(name, klass)
    valid_class = klass.is_a?(Class) && (klass < Record || (const_defined?(:Scalar) && klass < Scalar))
    valid_class ||= klass.is_a?(Record) || (const_defined?(:Scalar) && klass.is_a?(Scalar))
    unless name.is_a?(Symbol) && valid_class
      raise SchemaError, 'register expects a Symbol and a Record or Scalar class or prototype'
    end
    name = Registry.underscore_name(name).to_sym
    if builtin_type_name?(name)
      raise SchemaError, "type #{name} is built in"
    end
    refresh_type_classes
    RegisteredClasses.register('', name, klass)
  end

  def self.lookup(name, defaults = {})
    refresh_type_classes
    RegisteredClasses.find(defaults[:namespace] || '', name, defaults)
  end

  def self.type(spec, options = {}, defaults = {}, depth = 0)
    raise SchemaError, 'type nesting is too deep' if depth >= 64
    raise SchemaError, 'type options must be a Hash' unless options.is_a?(::Hash)
    if spec.is_a?(::Array)
      unless spec.length == 2 && spec[1].is_a?(::Hash)
        raise SchemaError, 'parameterized types use [type, options]'
      end
      return type(spec[0], spec[1].merge(options), defaults, depth + 1)
    end
    if spec.is_a?(Type)
      raise SchemaError, 'a prepared descriptor does not accept more options' unless options.empty?
      return spec
    end
    if spec.is_a?(Class)
      if spec.respond_to?(:abstract_endian_schema?) && spec.abstract_endian_schema?
        order = options.key?(:endian) ? options[:endian] : defaults[:endian]
        selected = spec.endian_variant(order)
        effective = options.dup
        effective.delete(:endian)
        return type(selected, effective, defaults, depth + 1)
      end
      if spec.respond_to?(:descriptor)
        return spec.descriptor(options, defaults)
      elsif spec < Record
        return RecordType.new(options.merge(:type => spec), defaults)
      elsif const_defined?(:Scalar) && spec < Scalar
        return spec.descriptor(options, defaults)
      end
      raise SchemaError, 'type classes must derive from Record or Scalar'
    end
    if spec.is_a?(Record) || (const_defined?(:Scalar) && spec.is_a?(Scalar))
      raise SchemaError, 'a type prototype does not accept more options' unless options.empty?
      return spec.__prototype_descriptor(defaults)
    end
    raise SchemaError, 'type must be a Symbol, class, prototype, descriptor, or [type, options]' unless spec.is_a?(Symbol)
    spec = Registry.underscore_name(spec).to_sym
    builder = @descriptor_builders[spec]
    return builder.call(options, defaults, depth) if builder
    @type_matchers.each do |matcher|
      descriptor = matcher.call(spec, options, defaults, depth)
      return descriptor if descriptor
    end
    integer = Record::INTEGER_TYPES[spec]
    return IntegerType.new(options, defaults, integer) if integer
    case spec
    when :integer, :uint, :int
      if spec == :uint || spec == :int
        if options.key?(:signed) && options[:signed] != (spec == :int)
          raise SchemaError, 'signed conflicts with the explicit integer type'
        end
        options = options.merge(:signed => spec == :int)
      end
      IntegerType.new(options, defaults)
    when :string then StringType.new(options, defaults)
    when :stringz then StringzType.new(options, defaults)
    when :record
      klass = options[:type]
      if klass.is_a?(Class) && klass.respond_to?(:abstract_endian_schema?) && klass.abstract_endian_schema?
        effective = options.dup
        order = effective.key?(:endian) ? effective.delete(:endian) : defaults[:endian]
        effective[:type] = klass.endian_variant(order)
        RecordType.new(effective, defaults)
      else
        RecordType.new(options, defaults)
      end
    when :array then ArrayType.new(options, defaults, depth)
    when :rest then RestType.new(options, defaults)
    when :count_bytes_remaining then RemainingType.new(options, defaults)
    when :buffer then BufferType.new(options, defaults, depth)
    else
      registered = lookup(spec, defaults)
      raise SchemaError, "unknown type #{spec}" unless registered
      type(registered, options, defaults, depth + 1)
    end
  end

  class Type
    attr_reader :kind, :options, :bits, :signed, :endian, :type

    def initialize(kind, options, allowed)
      @kind = kind
      @bits, @signed, @endian, @type = nil, false, nil, nil
      raise SchemaError, 'type options must be a Hash' unless options.is_a?(::Hash)
      common = [:initial_value, :value, :assert, :onlyif, :hide,
                :byte_align, :pad_byte, :verify_padding]
      options.each_key do |key|
        raise SchemaError, "unsupported #{kind} option #{key}" unless (allowed + common).include?(key)
      end
      if options.key?(:initial_value) && options.key?(:value)
        raise SchemaError, 'initial_value and value are mutually exclusive'
      end
      if options.key?(:hide) && options[:hide] != true && options[:hide] != false
        raise SchemaError, 'field hide must be true or false'
      end
      if options.key?(:byte_align)
        alignment = options[:byte_align]
        unless alignment.is_a?(Symbol) || Expressions.callable?(alignment) ||
            (alignment.is_a?(::Integer) && alignment > 0)
          raise SchemaError, 'byte_align must be a positive Integer, Symbol, or Proc'
        end
      elsif ![:skip, :align].include?(kind) && (options.key?(:pad_byte) || options.key?(:verify_padding))
        raise SchemaError, 'padding options require byte_align'
      end
      if options.key?(:pad_byte)
        fill = options[:pad_byte]
        unless fill.is_a?(Symbol) || Expressions.callable?(fill) || (fill.is_a?(::Integer) && fill >= 0 && fill <= 255)
          raise SchemaError, 'pad_byte must be a byte Integer, Symbol, or Proc'
        end
      end
      if options.key?(:verify_padding) && options[:verify_padding] != true && options[:verify_padding] != false
        raise SchemaError, 'verify_padding must be true or false'
      end
      if [:record, :array, :buffer].include?(kind) && options.key?(:value)
        raise SchemaError, 'value is supported only on scalar fields'
      end
      @options = options.dup
    end

    def finish
      @options.freeze
      freeze
    end

    def validate_references(seen, names)
      [:length, :read_length, :initial_length, :max_length, :bits, :nbits,
       :byte_align, :pad_byte, :boundary, :to_abs_offset, :to_rel_offset].each do |key|
        next unless @options.key?(key)
        expression = @options[key]
        if expression.is_a?(Symbol)
          if names.include?(expression) && !seen[expression]
            raise SchemaError, "#{key} must refer to an earlier field"
          end
        elsif !Expressions.callable?(expression) && !(expression.is_a?(::Integer) && expression >= 0)
          raise SchemaError, "#{key} must be a nonnegative Integer, field Symbol, or Proc"
        end
      end
      if @options[:onlyif].is_a?(Symbol) && names.include?(@options[:onlyif]) && !seen[@options[:onlyif]]
        raise SchemaError, 'onlyif must refer to an earlier field'
      end
      @type.validate_references(seen, names) if @type.is_a?(Type)
    end

    def length(owner, key, error_class = DecodeError)
      count = owner.evaluate_parameter(@options[key])
      unless count.is_a?(::Integer) && count >= 0
        raise error_class, "#{key} must be a nonnegative Integer"
      end
      count
    end

    def validate_owner_references(owner)
      [:length, :read_length, :initial_length, :max_length, :bits, :nbits,
       :byte_align, :pad_byte, :boundary, :to_abs_offset, :to_rel_offset].each do |key|
        expression = @options[key]
        if expression.is_a?(Symbol) && !owner.__can_resolve_parameter_name?(expression)
          raise SchemaError, "unknown #{key} parameter or field #{expression}"
        end
      end
      @type.validate_owner_references(owner) if @type.is_a?(Type)
    end

    def normalize_cached(value, owner, context = nil)
      value
    end

    def expose(value, owner); value; end
    def assign(current, value, owner); normalize(value, owner); end
    def layout_parameter(owner, key); owner.evaluate_parameter(@options[key]); end
    def included?(owner)
      !@options.key?(:onlyif) || !!owner.evaluate_parameter(@options[:onlyif])
    end

    def computed?
      @options.key?(:value)
    end

    def computed_value(owner)
      normalize(owner.evaluate_parameter(@options[:value]), owner)
    end

    def default(owner, context = nil)
      if @options.key?(:initial_value)
        initial = owner.evaluate_parameter(@options[:initial_value])
        normalize(owner.copy_type_default(initial, context), owner)
      elsif @options.key?(:value)
        normalize(owner.evaluate_parameter(@options[:value]), owner)
      else
        default_value(owner, context)
      end
    end

    def read_checked(owner, reader, context)
      Layout.align_field(owner, self, reader, Layout.origin_bit(owner), false)
      value = read(owner, reader, context)
      owner.defer_type_validation(self, value) if @options.key?(:assert) || @options.key?(:value)
      value
    end

    def write_checked(owner, value, writer, context)
      check_value(owner, value, EncodeError)
      Layout.align_field(owner, self, writer, Layout.origin_bit(owner), true)
      write(owner, value, writer, context)
    end

    def check_value(owner, value, error_class)
      value = expose(value, owner)
      if @options.key?(:assert)
        expected = @options[:assert]
        comparison = if value.is_a?(::Array) || value.is_a?(::Hash)
          Context.new(owner.type_context.limits)
        end
        valid = Expressions.callable?(expected) ? Expressions.evaluate(expected, owner, value) : Codec.values_equal?(value, expected, comparison)
        raise error_class, 'type assertion failed' unless valid
      end
      if @options.key?(:value) && !Codec.values_equal?(value, normalize(owner.evaluate_parameter(@options[:value]), owner))
        raise error_class, 'array or buffer value does not match its computed value'
      end
    end
  end

  class IntegerType < Type
    attr_reader :overflow

    def initialize(options, defaults, spec = nil)
      super(:integer, options, [:bits, :signed, :endian, :overflow])
      @bits = spec ? spec[0] : @options[:bits]
      @signed = spec ? spec[1] : (@options.key?(:signed) ? @options[:signed] : false)
      @endian = (spec && spec[2]) || (@options.key?(:endian) ? @options[:endian] : defaults[:endian])
      @endian = :little if @bits == 8 && @endian.nil? && !@options.key?(:endian)
      @overflow = (@options.key?(:overflow) ? @options[:overflow] : (defaults.key?(:overflow) ? defaults[:overflow] : :raise))
      if spec && @options.key?(:bits)
        begin
          Codec.validate_integer_width(@options[:bits])
        rescue ArgumentError, TypeError => error
          raise SchemaError, error.message
        end
      end
      if spec && ((@options.key?(:bits) && @options[:bits] != @bits) ||
                  (@options.key?(:signed) && @options[:signed] != @signed) ||
                  (spec[2] && @options.key?(:endian) && @options[:endian] != spec[2]))
        raise SchemaError, 'integer parameters conflict with the explicit type'
      end
      begin
        Codec.validate_integer_width(@bits)
        Codec.validate_integer_sign(@signed)
        Codec.validate_integer_order(@endian)
        Codec.validate_overflow(@overflow)
      rescue ArgumentError, TypeError => error
        raise SchemaError, error.message
      end
      finish
    end

    def default_value(owner, context = nil); 0; end

    def normalize(value, owner)
      value = value.snapshot if BinData.const_defined?(:Scalar) && value.is_a?(Scalar)
      Codec.normalize_integer(value, @bits, @signed, @overflow)
    end

    def normalize_cached(value, owner, context = nil); normalize(value, owner); end

    def read(owner, reader, context)
      Codec.decode_integer(reader.read(@bits / 8), @bits, @signed, @endian)
    end

    def write(owner, value, writer, context)
      context.check_bytes(@bits / 8)
      writer.write(Codec.encode_integer(normalize(value, owner), @bits, @signed, @endian))
    end
  end

  class StringType < Type
    def initialize(options, defaults)
      super(:string, options, [:length, :read_length])
      if @options.key?(:length) == @options.key?(:read_length)
        raise SchemaError, 'string requires exactly one of length or read_length'
      end
      finish
    end

    def default_value(owner, context = nil); ''.b; end
    def normalize(value, owner); Codec.binary(value); end

    def read(owner, reader, context)
      reader.read(length(owner, @options.key?(:length) ? :length : :read_length))
    end

    def write(owner, value, writer, context)
      value = normalize(value, owner)
      count = length(owner, @options.key?(:length) ? :length : :read_length, EncodeError)
      context.check_bytes(count)
      raise EncodeError, "expected #{count} string bytes, got #{value.bytesize}" unless Codec.values_equal?(value.bytesize, count)
      writer.write(value)
    end
  end

  class StringzType < Type
    def initialize(options, defaults)
      super(:stringz, options, [:max_length])
      finish
    end

    def default_value(owner, context = nil); ''.b; end
    def normalize(value, owner); Codec.binary(value); end

    def read(owner, reader, context)
      maximum = @options.key?(:max_length) ? length(owner, :max_length) : nil
      result = ''.b
      loop do
        raise DecodeError, 'no NUL within max_length' if maximum && result.bytesize >= maximum
        byte = reader.read(1)
        break if byte.getbyte(0) == 0
        result << byte
      end
      result
    end

    def write(owner, value, writer, context)
      value = normalize(value, owner)
      raise EncodeError, 'stringz contains an embedded NUL' if value.include?("\0")
      if @options.key?(:max_length) && value.bytesize + 1 > length(owner, :max_length, EncodeError)
        raise EncodeError, 'stringz exceeds max_length including NUL'
      end
      context.check_bytes(value.bytesize + 1)
      writer.write(value)
      writer.write("\0")
    end
  end

  class RecordType < Type
    def initialize(options, defaults)
      klass = options[:type]
      raise SchemaError, 'record requires a Record subclass' unless klass.is_a?(Class) && klass < Record
      super(:record, options, [:type] + klass.parameter_names)
      @type = klass
      @parameters = {}
      @type.parameter_names.each { |name| @parameters[name] = @options[name] if @options.key?(name) }
      @type.prepare_parameters(@parameters)
      @parameters.freeze
      finish
    end

    def default_value(owner, context = nil)
      (context || owner.type_context).record { new_value(owner) }
    end

    def normalize(value, owner)
      return value.__bind(owner) if value.is_a?(@type)
      raise TypeError, 'record requires its declared class or a Hash' unless value.is_a?(::Hash)
      new_value(owner).assign(value)
    end

    def normalize_cached(value, owner, context = nil); normalize(value, owner); end

    def new_value(owner)
      result = @type.parameter_names.empty? ? @type.new : @type.new({}, @parameters)
      result.__bind(owner)
    end

    def read(owner, reader, context); new_value(owner).decode_record(reader, context); end
    def write(owner, value, writer, context); normalize(value, owner).encode_record(writer, context); end
  end

  class ArrayType < Type
    # Predicate locals belong to one completed element. Keep them separate
    # from element parameter scopes so nested arrays retain their own index.
    class TerminationScope < ElementScope
      attr_reader :element, :array

      def initialize(parent, index, element, array)
        @element, @array = element, array
        super(parent, index)
      end

      def evaluate_parameter(expression, overrides = nil)
        return super if overrides
        return @element if expression == :element
        return @array if expression == :array
        super
      end

      def __can_resolve_parameter_name?(name)
        name == :element || name == :array || super
      end
    end

    def initialize(options, defaults, depth)
      super(:array, options, [:type, :initial_length, :read_until, :strict_length])
      raise SchemaError, 'array requires type' unless @options[:type]
      if @options.key?(:initial_length) && @options.key?(:read_until)
        raise SchemaError, 'array initial_length and read_until are mutually exclusive'
      end
      if @options.key?(:read_until) && @options[:read_until] != :eof && !Expressions.callable?(@options[:read_until])
        raise SchemaError, 'array read_until must be callable or :eof'
      end
      if @options.key?(:strict_length)
        unless @options[:strict_length] == true || @options[:strict_length] == false
          raise SchemaError, 'array strict_length must be true or false'
        end
        raise SchemaError, 'array strict_length requires initial_length' unless @options.key?(:initial_length)
      end
      @type = BinData.type(@options[:type], {}, defaults, depth + 1)
      # Keep schema metadata independent of the caller's mutable [type, options].
      @options[:type] = @type
      finish
    end

    def fixed_length?; @options.key?(:initial_length); end
    def eof?; @options[:read_until] == :eof; end
    def sentinel?; Expressions.callable?(@options[:read_until]); end
    def strict_length?; @options.key?(:strict_length) ? @options[:strict_length] : true; end

    def declared_length(owner, error_class = DecodeError)
      fixed_length? ? length(owner, :initial_length, error_class) : 0
    end

    def termination_scope(owner, index, element, array)
      TerminationScope.new(owner, index, element, array)
    end

    def terminated?(owner, index, value, array)
      element = @type.expose(value, owner.element_scope(index))
      termination_scope(owner, index, element, array).evaluate_parameter(@options[:read_until])
    end

    def default_value(owner, context = nil)
      unless context
        active = owner.type_context
        limits = active.limits.merge(:max_total_elements => active.remaining_elements, :max_depth => active.remaining_depth)
        context = Context.new(limits)
      end
      context.record do
        count = declared_length(owner)
        context.array(count)
        result = []
        count.times { |index| result << @type.default(owner.element_scope(index), context) }
        result
      end
    end

    def normalize(value, owner)
      if BinData.const_defined?(:Scalar) && value.is_a?(Scalar) && value.descriptor.kind == :array
        # Keep compatible nested values (and cached Choice branches) when
        # assigning a standalone array, while giving the recipient its own
        # outer container.
        return normalize_cached(value.value.dup, owner)
      end
      raise TypeError, 'array requires an Array' unless value.is_a?(::Array)
      context = owner.active_type_context
      context.check_array(value.length) if context
      result = []
      value.each_with_index { |item, index| result << @type.normalize(item, owner.element_scope(index)) }
      result
    end

    def normalize_cached(value, owner, context = nil)
      if BinData.const_defined?(:Scalar) && value.is_a?(Scalar) && value.descriptor.kind == :array
        value = value.value.dup
      end
      raise TypeError, 'array requires an Array' unless value.is_a?(::Array)
      if context.nil? && owner.active_type_context
        active = owner.active_type_context
        context = Context.new(active.limits.merge(:max_total_elements => active.remaining_elements))
      end
      if context
        context.record do
          context.array(value.length)
          normalize_items(value, owner, context)
        end
      else
        normalize_items(value, owner, nil)
      end
      value
    end

    def normalize_items(value, owner, context)
      value.each_with_index do |item, index|
        normalized = @type.normalize_cached(item, owner.element_scope(index), context)
        if value.frozen?
          # Older mruby numeric identity can truncate a bigint when comparing
          # it with a native Integer. Compare exact decimal values in this
          # uncommon frozen case; writable arrays always receive normalization.
          unchanged = if item.is_a?(::Integer) && normalized.is_a?(::Integer)
            item.to_s == normalized.to_s
          else
            normalized.equal?(item)
          end
          value[index] = normalized unless unchanged
        else
          value[index] = normalized
        end
      end
    end

    def read(owner, reader, context)
      reader.mark_position
      context.record do
        result = []
        if eof? || sentinel?
          index = 0
          loop do
            break if eof? && reader.at_end?
            reserve_element(index, context)
            before = reader.bit_position
            item = @type.read_checked(owner.element_scope(index), reader, context)
            result << item
            break if sentinel? && terminated?(owner, index, item, result)
            unless reader.bit_position > before
              raise DecodeError, 'array element did not advance input'
            end
            index += 1
          end
        else
          count = declared_length(owner)
          context.array(count)
          count.times { |index| result << @type.read_checked(owner.element_scope(index), reader, context) }
        end
        result
      end
    end

    def write(owner, value, writer, context)
      writer.mark_position
      raise TypeError, 'array requires an Array' unless value.is_a?(::Array)
      context.record do
        count = value.length
        if fixed_length? && strict_length? && !Codec.values_equal?(count, declared_length(owner, EncodeError))
          raise EncodeError, 'array count mismatch'
        end
        raise EncodeError, 'array has no terminating element' if sentinel? && count == 0
        context.array(count)
        prefix = sentinel? ? [] : nil
        count.times do |index|
          item = value[index]
          before = writer.bit_position
          @type.write_checked(owner.element_scope(index), item, writer, context)
          terminating = false
          if sentinel?
            prefix << item
            terminating = terminated?(owner, index, item, prefix)
            if terminating && index + 1 != count
              raise EncodeError, 'array has elements after its terminator'
            end
            if !terminating && index + 1 == count
              raise EncodeError, 'array has no terminating element'
            end
          end
          if (eof? || sentinel?) && !terminating && writer.bit_position <= before
            raise EncodeError, 'array element did not advance output'
          end
        end
        if eof? && writer.bit_offset != 0
          raise EncodeError, 'EOF array must end at a complete byte boundary'
        end
      end
    end

    def reserve_element(index, context)
      if index >= context.limits[:max_array_length]
        raise LimitError, 'array length limit exceeded'
      end
      # Reserve incrementally: rechecking the accumulated array length against
      # the remaining cumulative budget would charge earlier elements twice.
      context.array(1)
    end
  end

  class RestType < Type
    def initialize(options, defaults)
      super(:rest, options, [])
      finish
    end

    def default_value(owner, context = nil); ''.b; end
    def normalize(value, owner); Codec.binary(value); end
    def read(owner, reader, context); reader.read_remaining; end
    def write(owner, value, writer, context); writer.write(normalize(value, owner)); end
  end

  class RemainingType < Type
    def initialize(options, defaults)
      super(:count_bytes_remaining, options, [])
      unless options.empty?
        raise SchemaError, 'count_bytes_remaining is a read-derived value without options'
      end
      finish
    end

    def default_value(owner, context = nil); 0; end
    def normalize(value, owner)
      raise TypeError, 'remaining count must be a nonnegative Integer' unless value.is_a?(::Integer) && value >= 0
      value
    end
    def read(owner, reader, context); reader.remaining; end
    def write(owner, value, writer, context); nil; end
  end

  class BufferType < Type
    def initialize(options, defaults, depth)
      super(:buffer, options, [:type, :length, :exact])
      unless @options[:type] && @options.key?(:length)
        raise SchemaError, 'buffer requires type and length'
      end
      unless [true, false].include?((@options.key?(:exact) ? @options[:exact] : true))
        raise SchemaError, 'buffer exact must be true or false'
      end
      @type = BinData.type(@options[:type], {}, defaults, depth + 1)
      @options[:type] = @type
      if @type.computed? && @options.key?(:initial_value)
        raise SchemaError, 'a computed buffer cannot also have an initial_value'
      end
      finish
    end

    def default_value(owner, context = nil)
      context ||= owner.type_context
      context.record { @type.default(owner, context) }
    end
    def normalize(value, owner); @type.normalize(value, owner); end
    def normalize_cached(value, owner, context = nil); @type.normalize_cached(value, owner, context); end
    def expose(value, owner); @type.expose(value, owner); end
    def assign(current, value, owner); @type.assign(current, value, owner); end
    def computed?; @type.computed?; end
    def computed_value(owner); @type.computed_value(owner); end

    def read(owner, reader, context)
      result = nil
      context.record do
        reader.with_region(length(owner, :length), :exact => (@options.key?(:exact) ? @options[:exact] : true)) do |region|
          result = @type.read_checked(owner, region, context)
        end
      end
      result
    end

    def write(owner, value, writer, context)
      context.record do
        writer.with_region(length(owner, :length, EncodeError), :exact => (@options.key?(:exact) ? @options[:exact] : true)) do |region|
          @type.write_checked(owner, value, region, context)
        end
      end
    end
  end
end
