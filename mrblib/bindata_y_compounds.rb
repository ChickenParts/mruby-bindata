# Inline records, tagged alternatives and values that occupy no wire bytes.
module BinData
  module CompoundValues
    def self.snapshot(value, context)
      if value.respond_to?(:snapshot_with_context)
        value.snapshot_with_context(context)
      elsif value.is_a?(Scalar)
        snapshot(value.snapshot, context)
      elsif value.is_a?(::Array)
        context.record do
          context.array(value.length)
          value.map { |item| snapshot(item, context) }
        end
      elsif value.is_a?(::Hash)
        result = {}
        context.record { value.each { |key, item| result[key] = snapshot(item, context) } }
        result
      elsif value.is_a?(::String)
        value.dup
      else
        value
      end
    end

    def self.copy(value, context)
      if value.respond_to?(:copy_with_context)
        value.copy_with_context(context)
      elsif value.is_a?(::Array)
        context.record do
          context.array(value.length)
          value.map { |item| copy(item, context) }
        end
      elsif value.is_a?(::Hash)
        result = {}
        context.record { value.each { |key, item| result[key] = copy(item, context) } }
        result
      elsif value.is_a?(::String)
        value.dup
      else
        value
      end
    end
  end

  # Collecting declarations separately permits numeric choice keys and unnamed
  # array elements without treating either as a Ruby method name.
  class CompoundDeclarations
    attr_reader :entries, :defaults

    def initialize(defaults = {})
      @entries, @defaults, @hidden = [], defaults.dup, []
    end

    def endian(order = nil)
      return @defaults[:endian] if order.nil?
      raise SchemaError, 'endian must precede compound declarations' unless @entries.empty?
      raise SchemaError, 'endian must be :little or :big' unless [:little, :big].include?(order)
      @defaults[:endian] = order
    end

    def overflow(policy = nil)
      return @defaults[:overflow] if policy.nil?
      raise SchemaError, 'overflow must precede compound declarations' unless @entries.empty?
      Codec.validate_overflow(policy)
      @defaults[:overflow] = policy
    end

    def search_namespace(*names)
      update_type_search(:search_namespace, names)
    end

    def search_prefix(*names)
      update_type_search(:search_prefix, names)
    end

    def update_type_search(key, names)
      return @defaults[key] || [] if names.empty?
      raise SchemaError, 'compound schema is already in use' if @defaults.frozen?
      values = []
      names.each do |name|
        entries = name.is_a?(::Array) ? name : [name]
        entries.each do |entry|
          unless entry.is_a?(Symbol) || entry.is_a?(::String) || entry.is_a?(Module)
            raise SchemaError, 'type searches require named namespaces or prefixes'
          end
          value = entry.is_a?(Module) ? entry.name : entry.to_s
          raise SchemaError, 'type searches cannot use anonymous or empty names' if !value || value.empty?
          values << value.dup.freeze
        end
      end
      @defaults[key] = ((@defaults[key] || []) + values).uniq.freeze
    end

    def hide(*names)
      @hidden.concat(names)
    end

    def field(type, name = nil, options = {}, &block)
      if name.is_a?(::Hash)
        raise SchemaError, 'field options were provided twice' unless options.empty?
        options, name = name, nil
      end
      type, options = CompoundDSL.prepare(type, options, @defaults, &block) if block
      descriptor = BinData.type(type, options, @defaults)
      name = name.dup.freeze if name.is_a?(::String)
      @entries << [name, descriptor].freeze
      descriptor
    end

    def method_missing(type, *args, &block)
      raise ArgumentError, 'a declaration expects a name and optional options' if args.length > 2
      field(type, args[0], args[1] || {}, &block)
    end

    def skip(name = nil, options = {}, &block); field(:skip, name, options, &block); end

    def to_struct
      schema = Class.new(Struct)
      schema.__set_type_namespace(@defaults[:namespace]) if @defaults[:namespace]
      schema.search_namespace(*(@defaults[:search_namespace] || []))
      schema.search_prefix(*(@defaults[:search_prefix] || []))
      schema.endian(@defaults[:endian]) if @defaults[:endian]
      schema.overflow(@defaults[:overflow]) if @defaults[:overflow]
      @entries.each { |name, descriptor| schema.add_field(Field.new(name, descriptor)) }
      schema.hide(*@hidden) unless @hidden.empty?
      schema.finalize_schema
      schema
    end

    def to_object
      raise SchemaError, 'a compound block must declare at least one type' if @entries.empty?
      return @entries[0][1] if @entries.length == 1 && @hidden.empty?
      StructType.new({ :fields => to_struct }, @defaults, 0)
    end

    def to_choices
      raise SchemaError, 'a choice block must declare at least one alternative' if @entries.empty?
      unnamed = @entries.count { |entry| entry[0].nil? }
      if unnamed > 0 && unnamed != @entries.length
        raise SchemaError, 'choice alternatives must either all have keys or all omit keys'
      end
      entries = []
      @entries.each_with_index do |entry, index|
        key = unnamed > 0 ? index : entry[0]
        if entries.any? { |previous| ChoiceType.same_key?(previous[0], key) }
          raise SchemaError, "duplicate choice key #{key}"
        end
        entries << [key, entry[1]]
      end
      PreparedChoices.new(entries)
    end
  end

  class PreparedChoices
    attr_reader :entries

    def initialize(entries)
      @entries = entries.map { |entry| entry.dup.freeze }.freeze
      freeze
    end
  end

  module CompoundDSL
    def self.prepare(type, options, defaults, &block)
      raise SchemaError, 'type options must be a Hash' unless options.is_a?(::Hash)
      case type
      when :struct, :record
        raise SchemaError, 'an inline struct cannot also declare fields or type' if options.key?(:fields) || options.key?(:type)
        schema = build_struct(options, defaults, &block)
        [StructType.new(options.merge(:fields => schema), defaults, 0), {}]
      when :choice
        raise SchemaError, 'a choice block cannot also declare choices' if options.key?(:choices)
        declarations = CompoundDeclarations.new(defaults)
        declarations.instance_eval(&block)
        [:choice, options.merge(:choices => declarations.to_choices)]
      when :skip
        raise SchemaError, 'a skip block cannot also declare until_valid' if options.key?(:until_valid)
        [:skip, options.merge(:until_valid => build_struct({}, defaults, &block))]
      when :array, :buffer, :section, :delayed_io
        raise SchemaError, 'a compound block cannot also declare type' if options.key?(:type)
        declarations = CompoundDeclarations.new(defaults)
        declarations.instance_eval(&block)
        [type, options.merge(:type => declarations.to_object)]
      else
        raise SchemaError, "#{type} does not accept a compound block"
      end
    end

    def self.build_struct(options, defaults = {}, depth = 0, &block)
      raise SchemaError, 'type nesting is too deep' if depth >= 64
      fields = options[:fields]
      if fields.is_a?(Class) && fields < Record
        raise SchemaError, 'a prepared struct cannot also have a block' if block
        return fields
      end
      unless block || fields.is_a?(::Array)
        raise SchemaError, 'struct requires a fields Array or a declaration block'
      end
      raise SchemaError, 'struct fields and a declaration block are mutually exclusive' if block && options.key?(:fields)
      schema = Class.new(Struct)
      namespace = options.key?(:namespace) ? options[:namespace] : defaults[:namespace]
      schema.__set_type_namespace(namespace) if namespace
      schema.search_namespace(*(options[:search_namespace] || defaults[:search_namespace] || []))
      schema.search_prefix(*(options[:search_prefix] || defaults[:search_prefix] || []))
      order = options.key?(:endian) ? options[:endian] : defaults[:endian]
      policy = options.key?(:overflow) ? options[:overflow] : defaults[:overflow]
      schema.endian(order) if order
      schema.overflow(policy) if policy
      if block
        schema.class_eval(&block)
      else
        fields.each do |declaration|
          unless declaration.is_a?(::Array) && declaration.length >= 1 && declaration.length <= 3
            raise SchemaError, 'struct fields use [type, name, options]'
          end
          descriptor = BinData.type(declaration[0], declaration[2] || {}, schema.type_resolution_defaults, depth + 1)
          schema.add_field(Field.new(declaration[1], descriptor))
        end
      end
      hidden = options[:hide]
      if hidden && hidden != true
        hidden = [hidden] unless hidden.is_a?(::Array)
        schema.hide(*hidden)
      end
      schema.finalize_schema
      schema
    end
  end

  class StructType < RecordType
    def initialize(options, defaults, depth = 0)
      raise SchemaError, 'type nesting is too deep' if depth >= 64
      schema = CompoundDSL.build_struct(options, defaults, depth)
      if schema.abstract_endian_schema?
        order = options[:endian] == :big_and_little ? defaults[:endian] : (options[:endian] || defaults[:endian])
        schema = schema.endian_variant(order)
      end
      record_options = options.dup
      [:fields, :endian, :overflow, :namespace, :search_namespace, :search_prefix].each { |key| record_options.delete(key) }
      record_options.delete(:hide) unless record_options[:hide] == true || record_options[:hide] == false
      record_options[:type] = schema
      super(record_options, defaults)
    end
  end

  # Struct.new accepts a schema as parameters. Subclasses behave like Record.
  class Struct < Record
    class << self
      def new(*args, &block)
        return super(*args, &block) unless self == Struct
        raise ArgumentError, 'Struct expects optional values and schema parameters' if args.length > 2
        values = args.length == 2 ? args[0] : {}
        parameters = args.length == 2 ? args[1] : (args[0] || {})
        raise ArgumentError, 'struct parameters must be a Hash' unless parameters.is_a?(::Hash)
        descriptor = if block
          CompoundDSL.prepare(:struct, parameters, {}, &block)[0]
        else
          StructType.new(parameters, {})
        end
        descriptor.type.new(values)
      end

      def descriptor(options = {}, defaults = {})
        return BinData.type(self, options, defaults) if abstract_endian_schema?
        self == Struct ? StructType.new(options, defaults) : RecordType.new(options.merge(:type => self), defaults)
      end

      def read(source, parameters = {}, limits = nil, &block)
        return super(source, parameters, limits, &block) unless self == Struct
        new(parameters).read(source, limits || {}, &block)
      end

      def read_exact(source, parameters = {}, limits = nil, &block)
        return super(source, parameters, limits, &block) unless self == Struct
        new(parameters).read_exact(source, limits || {}, &block)
      end
    end
  end

  class ChoiceType < Type
    attr_reader :choices, :copy_on_change

    def self.same_key?(left, right)
      Codec.values_equal?(left, right)
    end

    def initialize(options, defaults, depth = 0)
      super(:choice, options, [:choices, :selection, :copy_on_change])
      unless @options.key?(:choices) && @options.key?(:selection)
        raise SchemaError, 'choice requires choices and selection'
      end
      raise SchemaError, 'a choice uses initial_value rather than value' if @options.key?(:value)
      @copy_on_change = @options.key?(:copy_on_change) ? @options[:copy_on_change] : false
      unless @copy_on_change == true || @copy_on_change == false
        raise SchemaError, 'copy_on_change must be true or false'
      end
      source = @options[:choices]
      pairs = if source.is_a?(PreparedChoices)
        source.entries
      elsif source.is_a?(::Hash)
        source.map { |key, spec| [key, spec] }
      elsif source.is_a?(::Array)
        result = []
        source.each_with_index { |spec, index| result << [index, spec] unless spec.nil? }
        result
      else
        raise SchemaError, 'choices must be a Hash or Array'
      end
      @choices = []
      pairs.each do |key, spec|
        unless key.is_a?(::Integer) || key.is_a?(::String) || key == true || key == false || key == :default
          raise SchemaError, 'choice keys must be Integers, Strings, booleans, or :default'
        end
        raise SchemaError, "duplicate choice key #{key}" if @choices.any? { |entry| self.class.same_key?(entry[0], key) }
        key = key.dup.freeze if key.is_a?(::String)
        descriptor = BinData.type(spec, {}, defaults, depth + 1)
        @choices << [key, descriptor].freeze
      end
      @choices.freeze
      @options[:choices] = PreparedChoices.new(@choices)
      finish
    end

    def validate_references(seen, names)
      super
      expression = @options[:selection]
      if expression.is_a?(Symbol) && names.include?(expression) && !seen[expression]
        raise SchemaError, 'selection must refer to an earlier field'
      end
      @choices.each { |entry| entry[1].validate_references(seen, names) }
    end

    def validate_owner_references(owner)
      super
      expression = @options[:selection]
      if expression.is_a?(Symbol) && !owner.__can_resolve_parameter_name?(expression)
        raise SchemaError, "unknown selection parameter or field #{expression}"
      end
      @choices.each { |entry| entry[1].validate_owner_references(owner) }
    end

    def selection(owner, error_class = IndexError)
      key = owner.evaluate_parameter(@options[:selection])
      raise error_class, 'choice selection returned nil' if key.nil?
      unless key.is_a?(::Integer) || key.is_a?(::String) || key == true || key == false || key == :default
        raise error_class, 'choice selection must be an Integer, String, boolean, or :default'
      end
      key
    end

    def selected_type(owner, error_class = IndexError)
      key = selection(owner, error_class)
      fallback = nil
      @choices.each do |entry|
        return [key, entry[1]] if self.class.same_key?(entry[0], key)
        fallback = entry[1] if entry[0] == :default
      end
      return [key, fallback] if fallback
      raise error_class, "choice selection #{key} does not exist"
    end

    def default_value(owner, context = nil)
      value = ChoiceValue.new(self, owner)
      context ||= owner.type_context
      context.record { value.current(context) }
      value
    end

    def normalize(value, owner)
      value = value.snapshot if value.is_a?(ChoiceValue) || value.is_a?(Choice)
      ChoiceValue.new(self, owner).assign(value)
    end

    def normalize_cached(value, owner, context = nil)
      if value.is_a?(ChoiceValue) && value.descriptor.equal?(self)
        value.bind(owner)
      else
        normalize(value, owner)
      end
    end

    def assign(current, value, owner)
      if current.is_a?(ChoiceValue) && current.descriptor.equal?(self)
        current.bind(owner).assign(value)
      elsif value.is_a?(ChoiceValue) && value.descriptor.equal?(self)
        value.copy_with_context(owner.type_context).bind(owner)
      else
        normalize(value, owner)
      end
    end

    def expose(value, owner)
      normalize_cached(value, owner).current
    end

    def read(owner, reader, context)
      context.record { ChoiceValue.new(self, owner).read(reader, context) }
    end

    def write(owner, value, writer, context)
      context.record { normalize_cached(value, owner, context).write(writer, context) }
    end

  end

  # A choice keeps one independent value per discriminator, including distinct
  # values for different keys that use the same explicit default alternative.
  class ChoiceValue
    attr_reader :descriptor

    def initialize(descriptor, owner)
      @descriptor, @owner, @entries, @last_entry = descriptor, owner, [], nil
    end

    def bind(owner)
      @owner = owner
      self
    end

    def current(context = nil, error_class = IndexError)
      entry = activate(context, error_class)
      entry[1].expose(entry[2], @owner)
    end

    def assign(value)
      value = value.snapshot if value.is_a?(ChoiceValue) || value.is_a?(Choice)
      key, type = @descriptor.selected_type(@owner)
      raise ArgumentError, 'computed choice alternatives are read-only' if type.computed?
      entry = find_entry(key)
      normalized = type.assign(entry && entry[2], value, @owner)
      store(key, type, normalized, @owner.type_context)
      self
    end

    def read(reader, context)
      key, type = @descriptor.selected_type(@owner, DecodeError)
      value = type.read_checked(@owner, reader, context)
      store(key, type, value, context)
      self
    end

    def write(writer, context)
      entry = activate(context, EncodeError)
      entry[1].write_checked(@owner, entry[2], writer, context)
    end

    def snapshot
      snapshot_with_context(Context.new({}))
    end

    def snapshot_with_context(context)
      context.record { CompoundValues.snapshot(current(context), context) }
    end

    def copy_with_context(context)
      result = ChoiceValue.new(@descriptor, @owner)
      last_copy = nil
      context.record do
        context.array(@entries.length)
        @entries.each do |entry|
          copy = result.store(entry[0], entry[1], CompoundValues.copy(entry[2], context), context)
          last_copy = copy if entry.equal?(@last_entry)
        end
      end
      result.remember(last_copy)
      result
    end

    def ==(other)
      other = other.snapshot if other.is_a?(ChoiceValue) || other.is_a?(Scalar)
      Codec.values_equal?(snapshot, other)
    end

    def to_i
      value = current
      raise TypeError, 'this choice does not contain an Integer' unless value.is_a?(::Integer)
      value
    end

    def to_s; current.to_s; end
    def inspect; "#<BinData::ChoiceValue: #{current.inspect}>"; end

    def method_missing(name, *args, &block)
      current.__send__(name, *args, &block)
    end

    def respond_to_missing?(name, include_private = false)
      current.respond_to?(name, include_private) || super
    end

    # Used when copying materialized alternatives without activating them.
    def store(key, type, value, context)
      entry = find_entry(key)
      if entry
        entry[2] = value
      else
        context.check_array(@entries.length + 1)
        key = key.dup.freeze if key.is_a?(::String)
        entry = [key, type, value]
        @entries << entry
      end
      @last_entry = entry
      entry
    end

    def remember(entry); @last_entry = entry; end

    private

    def find_entry(key)
      @entries.find { |entry| ChoiceType.same_key?(entry[0], key) }
    end

    def activate(context, error_class)
      context ||= @owner.type_context
      key, type = @descriptor.selected_type(@owner, error_class)
      entry = find_entry(key)
      changed = @last_entry && (!entry || !entry.equal?(@last_entry))
      if type.computed?
        value = type.computed_value(@owner)
      elsif @descriptor.copy_on_change && changed
        previous = @last_entry[1].expose(@last_entry[2], @owner)
        copy_context = Context.new(context.limits.merge(:max_depth => context.remaining_depth,
                                                        :max_total_elements => context.remaining_elements))
        copied = CompoundValues.snapshot(previous, copy_context)
        value = type.normalize(copied, @owner)
      elsif entry
        value = type.normalize_cached(entry[2], @owner, context)
      else
        value = type.default(@owner, context)
      end
      store(key, type, value, context)
    end
  end

  class VirtualType < Type
    def initialize(options, defaults)
      super(:virtual, options, [])
      finish
    end

    def default_value(owner, context = nil); nil; end
    def normalize(value, owner); value.is_a?(Scalar) ? value.snapshot : value; end
    def read(owner, reader, context); default(owner, context); end
    def write(owner, value, writer, context); nil; end
  end

  class Choice < Scalar
    type_spec :choice

    class << self
      def choice_declarations
        unless @choice_declarations
          inherited = superclass.respond_to?(:choice_declarations) ? superclass.choice_declarations : nil
          @choice_declarations = CompoundDeclarations.new((inherited ? inherited.defaults : {}).merge(type_resolution_defaults))
          if inherited
            superclass.lock_choice_schema!
            @choice_declarations.entries.concat(inherited.entries)
          end
        end
        @choice_declarations
      end

      def lock_choice_schema!
        @choice_schema_locked = true
        choice_declarations.entries.freeze
        choice_declarations.defaults.freeze
        lock_parameters!
      end

      def field(type, key = nil, options = {}, &block)
        raise SchemaError, 'choice schema is already in use' if @choice_schema_locked
        type_resolution_defaults.each { |key, value| choice_declarations.defaults[key] = value }
        choice_declarations.field(type, key, options, &block)
      end

      def skip(key = nil, options = {}, &block); field(:skip, key, options, &block); end

      def endian(order = nil)
        raise SchemaError, 'choice schema is already in use' if order && @choice_schema_locked
        choice_declarations.endian(order)
      end

      def overflow(policy = nil)
        raise SchemaError, 'choice schema is already in use' if policy && @choice_schema_locked
        choice_declarations.overflow(policy)
      end

      def descriptor(options = {}, defaults = {})
        effective = prepare_parameters(options)
        defaults = descriptor_resolution_defaults(defaults)
        unless choice_declarations.entries.empty? || effective.key?(:choices)
          options = options.merge(:choices => choice_declarations.to_choices)
        end
        result = if parameter_names.empty?
          BinData.type(:choice, options, defaults)
        else
          ParameterizedType.new(self, options, defaults)
        end
        lock_choice_schema!
        result
      end

      def method_missing(type, *args, &block)
        return super unless BinData.known_type?(type, choice_declarations.defaults.merge(type_resolution_defaults))
        raise ArgumentError, 'a choice declaration expects a key and optional options' if args.length > 2
        field(type, args[0], args[1] || {}, &block)
      end

      def respond_to_missing?(type, include_private = false)
        BinData.known_type?(type, choice_declarations.defaults.merge(type_resolution_defaults)) || super
      end
    end

    def initialize(*args)
      if args.length == 2 && args[0].is_a?(::Hash) && args[1].is_a?(::Hash)
        super(args[1])
        assign(args[0])
      else
        super(*args)
      end
    end

    def selection
      descriptor = @descriptor.is_a?(ChoiceType) ? @descriptor : @descriptor.type
      descriptor.selection(self)
    end

    def snapshot
      CompoundValues.snapshot(value, type_context)
    end

    def method_missing(name, *args, &block)
      value.__send__(name, *args, &block)
    end

    def respond_to_missing?(name, include_private = false)
      value.respond_to?(name, include_private) || super
    end
  end

  class Virtual < Scalar
    type_spec :virtual
  end

  class Record
    class << self
      def struct(name = nil, options = {}, &block); field(:struct, name, options, &block); end
      def choice(name = nil, options = {}, &block); field(:choice, name, options, &block); end
      def virtual(name = nil, options = {}); field(:virtual, name, options); end
    end
  end

  BinData.register_descriptor(:struct) { |options, defaults, depth| StructType.new(options, defaults, depth) }
  BinData.register_descriptor(:choice) { |options, defaults, depth| ChoiceType.new(options, defaults, depth) }
  BinData.register_descriptor(:virtual) { |options, defaults, depth| VirtualType.new(options, defaults) }
end
