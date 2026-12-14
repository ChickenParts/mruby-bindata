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
    attr_reader :name, :key, :descriptor

    def initialize(name, descriptor)
      @name, @descriptor = (name == '' ? nil : name), descriptor
      @key = @name || self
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
        if name.nil?
          fields << field
          return field
        end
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
        if fields.any? { |f| f.name == name } || parameter_names.include?(name) || instance_methods.include?(name) || private_instance_methods.include?(name)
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
      def field(type, name = nil, options = {}, &block)
        if name.is_a?(::Hash)
          raise ArgumentError, 'unnamed field options supplied twice' unless options.empty?
          name, options = nil, name
        end
        defaults = {:endian => endian, :overflow => overflow}
        type, options = CompoundDSL.prepare(type, options, defaults, &block) if block
        add_field(Field.new(name, BinData.type(type, options, defaults)))
      end

      def integer(name = nil, options = {})
        field(:integer, name, options)
      end

      def string(name = nil, options = {}); field(:string, name, options); end
      def stringz(name = nil, options = {}); field(:stringz, name, options); end
      def array(name = nil, options = {}, &block); field(:array, name, options, &block); end
      def rest(name = nil, options = {}); field(:rest, name, options); end
      def count_bytes_remaining(name = nil, options = {}); field(:count_bytes_remaining, name, options); end
      def buffer(name = nil, options = {}, &block); field(:buffer, name, options, &block); end

      # Declare this entry point explicitly: test harnesses and host programs
      # may already define Kernel#skip, which would bypass method_missing.
      def skip(name = nil, options = {}); field(:skip, name, options); end

      def record(name = nil, options = {}, &block)
        field(:record, name, options, &block)
      end

      def method_missing(name, *args, &block)
        return super unless BinData.known_type?(name)
        unless args.length <= 2
          raise ArgumentError, 'typed field expects an optional name and options'
        end
        field(name, args[0], args[1] || {}, &block)
      end

      def respond_to_missing?(name, include_private = false)
        BinData.known_type?(name) || super
      end

      def hide(*names)
        raise SchemaError, 'schema is already in use' if @schema_locked
        names.each { |name| raise SchemaError, 'hidden field names must be Symbols' unless name.is_a?(Symbol) }
        @hidden_fields = (hidden_fields + names).uniq.freeze
      end

      def hidden_fields
        inherited = superclass.respond_to?(:hidden_fields) ? superclass.hidden_fields : []
        (inherited + (@hidden_fields || [])).uniq
      end

      def finalize_schema
        return if @schema_locked
        seen = {}
        names = fields.map { |field| field.name }.select { |name| !name.nil? }
        names.each do |name|
          raise SchemaError, "field and parameter share the name #{name}" if parameter_names.include?(name)
        end
        hidden_fields.each { |name| raise SchemaError, "unknown hidden field #{name}" unless names.include?(name) }
        parameter_names.each { |name| seen[name] = true }
        fields.each do |field|
          field.descriptor.validate_references(seen, names)
          seen[field.name] = true if field.name
        end
        fields.freeze
        lock_parameters!
        @schema_locked = true
      end

      def read(source, parameters = {}, limits = nil)
        object, limits = prepare_read(parameters, limits)
        object.read(source, limits)
      end

      def read_exact(source, parameters = {}, limits = nil)
        object, limits = prepare_read(parameters, limits)
        object.read_exact(source, limits)
      end

      def prepare_read(parameters, limits)
        raise ArgumentError, 'read parameters must be a Hash' unless parameters.is_a?(::Hash)
        if limits.nil?
          supplied, limits = {}, {}
          parameters.each do |name, value|
            if parameter_names.include?(name)
              supplied[name] = value
            else
              limits[name] = value
            end
          end
          parameters = supplied
        end
        object = parameter_names.empty? && parameters.empty? ? new : new({}, parameters)
        [object, limits]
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
      define_singleton_method(name) do |field_name = nil, options = {}|
        field(name, field_name, options)
      end
      spec.freeze
    end
    INTEGER_TYPES.freeze

    def initialize(values = {}, parameters = {})
      self.class.finalize_schema
      raise SchemaError, 'record parameters must be a Hash' unless parameters.is_a?(::Hash)
      parameters.each_key do |name|
        raise SchemaError, "unknown record parameter #{name}" unless self.class.parameter_names.include?(name)
      end
      __initialize_parameters(parameters)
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
      decoded = fresh_record
      decoded.decode_record(reader, context)
      @values = decoded.instance_variable_get(:@values)
      @layout_result = decoded.instance_variable_get(:@layout_result)
      rebind_values
      self
    end

    def read_exact(source, options = {})
      raise TypeError, 'read_exact requires a String' unless source.is_a?(::String)
      context = Context.new(options)
      reader = Reader.new(source, context)
      decoded = fresh_record
      decoded.decode_record(reader, context)
      raise DecodeError, 'trailing bytes after record' unless reader.offset == source.bytesize
      @values = decoded.instance_variable_get(:@values)
      @layout_result = decoded.instance_variable_get(:@layout_result)
      rebind_values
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

    def field_names(include_hidden = false)
      self.class.fields.select do |field|
        field.name && (include_hidden || !hidden_field?(field))
      end.map { |field| field.name }
    end

    # Positions describe the last completed traversal. Explicit measurement
    # refreshes them after changes to mutable values, using the usual budgets.
    def measure_layout!(limits = {})
      raise SchemaError, 'cannot measure layout during a traversal' if @layout_frame
      to_binary_s(limits)
      self
    end

    def __layout_origin_bit
      layout_frame[:origin]
    end

    def abs_offset
      __layout_origin_bit / 8
    end

    def rel_offset
      origin = @parent && @parent.respond_to?(:__layout_origin_bit) ? @parent.__layout_origin_bit : 0
      abs_offset - origin / 8
    end

    def field_offset(name, options = {})
      position, frame = measured_field_position(name, options)
      options[:absolute] ? position / 8 : position / 8 - frame[:origin] / 8
    end

    def field_bit_offset(name, options = {})
      position, frame = measured_field_position(name, options)
      options[:absolute] ? position : position - frame[:origin]
    end

    # Internal traversal methods are public so nested records avoid reflection.
    def decode_record(reader, context)
      with_context(context) do
        with_record_layout(reader) do
          @reading = true
          @type_validations = []
          @skipped_fields = {}
          begin
            self.class.fields.each do |field|
              if field.descriptor.included?(self)
                Layout.align_field(self, field.descriptor, reader, __layout_origin_bit, false)
                value, position = reader.capture_position { decode_field(field, reader, context) }
                @values[field.key] = value
                @layout_frame[:fields][field.key] = position
              else
                @values.delete(field.key)
                @skipped_fields[field.key] = true
              end
            end
          ensure
            @reading = false
          end
          self.class.fields.each do |field|
            next if @skipped_fields[field.key]
            field.descriptor.check_value(self, @values[field.key], DecodeError)
          end
          @type_validations.each { |entry| entry[0].check_value(entry[2], entry[1], DecodeError) }
          @type_validations = nil
          @skipped_fields = nil
        end
      end
      self
    end

    def encode_record(writer, context)
      with_context(context) do
        with_record_layout(writer) do
          self.class.fields.each do |field|
            next unless field.descriptor.included?(self)
            value = get_field(field, true)
            field.descriptor.check_value(self, value, EncodeError)
            Layout.align_field(self, field.descriptor, writer, __layout_origin_bit, true)
            _, position = writer.capture_position { encode_field(field, value, writer, context) }
            @layout_frame[:fields][field.key] = position
          end
        end
      end
    end

    def snapshot_with_context(context)
      result = {}
      with_context(context) do
        self.class.fields.each do |field|
          next unless field.name && !hidden_field?(field) && field.descriptor.included?(self)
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
        result = fresh_record
        self.class.fields.each do |field|
          next if field.descriptor.computed? || !@values.key?(field.key)
          result.__send__(:set_field, field, copy_default(@values[field.key], context))
        end
      end
      result
    end

    private

    def layout_frame
      return @layout_frame if @layout_frame
      ancestor = active_ancestor_layout
      if ancestor
        frame = @layout_result
        frame = frame[:parent] while frame && !frame.equal?(ancestor)
        raise SchemaError, 'record has not been reached in this layout' unless frame
      end
      unless @layout_result
        if @parent && @parent.respond_to?(:measure_layout!)
          @parent.measure_layout!
        else
          measure_layout!
        end
      end
      raise SchemaError, 'record has no completed layout' unless @layout_result
      @layout_result
    end

    def active_ancestor_layout
      owner = @parent
      while owner
        frame = owner.instance_variable_get(:@layout_frame) if owner.is_a?(Record)
        return frame if frame
        owner = owner.respond_to?(:parent) ? owner.parent : nil
      end
      nil
    end

    def measured_field_position(name, options)
      unless options.is_a?(::Hash) && options.keys.all? { |key| key == :absolute } &&
          (!options.key?(:absolute) || options[:absolute] == true || options[:absolute] == false)
        raise ArgumentError, 'offset options accept only absolute: true or false'
      end
      field = find_field(name)
      frame = layout_frame
      unless frame[:fields].key?(field.key)
        raise SchemaError, "field #{field.name} has no position in this layout"
      end
      [frame[:fields][field.key], frame]
    end

    def with_record_layout(cursor)
      previous = @layout_frame
      ancestor = active_ancestor_layout
      shared = ancestor && ancestor[:cursor].equal?(cursor.__layout_identity)
      temporary = ancestor && (ancestor[:temporary] || !shared)
      restorations = temporary ? (shared ? ancestor[:restorations] : []) : nil
      frame = { :origin => cursor.bit_position, :fields => {},
                :cursor => cursor.__layout_identity, :parent => shared ? ancestor : nil,
                :temporary => temporary, :restorations => restorations }
      @layout_frame = frame
      mark_layout_origin(cursor)
      begin
        result = yield
        restorations << [self, @layout_result] if restorations
        @layout_result = frame
        result
      ensure
        # Descendants remain queryable inside an independent measurement.
        # Restore their enclosing-traversal positions only when it finishes.
        if temporary && !shared
          until restorations.empty?
            object, old_layout = restorations.pop
            object.instance_variable_set(:@layout_result, old_layout)
          end
        end
        @layout_frame = previous
      end
    end

    def mark_layout_origin(cursor)
      cursor.mark_position
    end

    def fresh_record
      result = self.class.parameter_names.empty? ? self.class.new : self.class.new({}, @parameter_inputs)
      result.__bind(@parent, @index)
    end

    def rebind_values
      self.class.fields.each do |field|
        next unless @values.key?(field.key)
        @values[field.key] = field.descriptor.normalize_cached(@values[field.key], self)
      end
    end

    def hidden_field?(field)
      field.options[:hide] == true || self.class.hidden_fields.include?(field.name)
    end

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
      if value.respond_to?(:copy_with_context)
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
      field = self.class.fields.find { |f| f.name && f.name == name }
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

    def get_field(field, raw = false)
      computed = !@reading && field.descriptor.computed?
      if !computed && @values.key?(field.key)
        value = @values[field.key]
        value = field.descriptor.normalize_cached(value, self)
        @values[field.key] = value
        return raw ? value : field.descriptor.expose(value, self)
      end
      if @reading && !(@skipped_fields && @skipped_fields[field.key])
        raise DecodeError, "#{field.name} has not been decoded yet"
      end
      raise SchemaError, "cyclic value/default for #{field.name}" if @evaluating[field.key]
      @evaluating[field.key] = true
      begin
        if computed
          value = field.descriptor.computed_value(self)
          return raw ? value : field.descriptor.expose(value, self)
        else
          value = default_value(field)
        end
        @values[field.key] = value
        raw ? value : field.descriptor.expose(value, self)
      ensure
        @evaluating.delete(field.key)
      end
    end

    def default_value(field)
      field.descriptor.default(self)
    end

    def set_field(field, value)
      raise ArgumentError, "computed field #{field.name} is read-only" if field.descriptor.computed?
      @values[field.key] = field.descriptor.assign(@values[field.key], value, self)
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
      if value.respond_to?(:snapshot_with_context)
        value.snapshot_with_context(context)
      elsif value.is_a?(::Array)
        context.record do
          context.array(value.length)
          value.map { |item| snapshot_value(item, context) }
        end
      elsif value.is_a?(::Hash)
        result = {}
        context.record do
          value.each { |key, item| result[key] = snapshot_value(item, context) }
        end
        result
      elsif value.is_a?(::String)
        value.dup
      else
        value
      end
    end

    public

    def evaluate_parameter(expression)
      super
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

    def defer_type_validation(descriptor, value, scope = self)
      if @reading
        @type_validations << [descriptor, value, scope]
      else
        descriptor.check_value(scope, value, DecodeError)
      end
    end
  end
end
