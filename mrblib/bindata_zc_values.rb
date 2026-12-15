# Shared data-object lifecycle and standalone wrappers for bounded wire types.
module BinData
  class Base
    # A prototype retains immutable schema and shared hook state. Only the
    # per-instance lifecycle runs, so materialized values never leak to copies.
    def new(value = nil, parent = nil)
      object = clone
      object.__bind(parent) unless parent.nil?
      object.__send__(:initialize_instance)
      object.assign(value) unless value.nil?
      object
    end

    def clear
      initialize_instance
      self
    end

    def to_hex(limits = {}, &block)
      bytes = to_binary_s(limits, &block)
      digits = '0123456789abcdef'
      result = ''.b
      bytes.each_byte do |byte|
        result << digits.byteslice(byte >> 4, 1)
        result << digits.byteslice(byte & 15, 1)
      end
      result
    end

    def pretty_print(printer); printer.pp(snapshot); end
    def =~(other); snapshot =~ other; end
    def bit_aligned?; false; end

    def debug_name
      parent && parent.respond_to?(:debug_name_of) ? parent.debug_name_of(self) : 'obj'
    end

    def debug_name_of(child); debug_name; end

    protected

    def initialize_shared_instance; end

    def initialize_instance
      @parameter_evaluating = {}
      @active_context = nil
      @layout_origin_bit = nil
    end

    def checked_num_bytes(count, context)
      unless count.is_a?(::Numeric) && count >= 0 && (!count.respond_to?(:finite?) || count.finite?)
        raise EncodeError, 'do_num_bytes must return a finite nonnegative size'
      end
      size = count.ceil
      context.check_bytes(size)
      size
    end
  end

  class Scalar
    def bit_aligned?; @descriptor.kind == :bit; end
  end

  class Record
    def __prototype_descriptor(defaults = {})
      RecordType.new(@parameter_inputs.merge(:type => self.class), defaults)
    end

    def clear?
      return false if @record_assigned
      @values.each_value do |child|
        return false if child.respond_to?(:clear?) && !child.clear?
      end
      true
    end

    def debug_name_of(child)
      self.class.fields.each do |field|
        if field.name && @values[field.key].equal?(child)
          return "#{debug_name}.#{field.name}"
        end
      end
      debug_name
    end

    protected

    def initialize_instance
      super
      @values, @evaluating = {}, {}
      @reading = @deferred_reading = @record_assigned = false
      @layout_frame = @layout_result = nil
      @type_validations = @skipped_fields = nil
    end

    def do_num_bytes
      to_binary_s(type_context.limits).bytesize
    end
  end

  class Array
    def debug_name_of(child)
      position = find_index_of(child)
      position.nil? ? debug_name : "#{debug_name}[#{position}]"
    end
  end

  # Buffer and Section subclasses accept a single unnamed child or an inline
  # struct. Declaration state is copied before a subclass extends the schema.
  module WrappedTypeDeclarations
    def wrapped_declarations
      unless @wrapped_declarations
        inherited = superclass.respond_to?(:wrapped_declarations) ? superclass.wrapped_declarations : nil
        defaults = (inherited ? inherited.defaults : {}).merge(type_resolution_defaults)
        @wrapped_declarations = CompoundDeclarations.new(defaults)
        if inherited
          superclass.lock_wrapped_schema!
          @wrapped_declarations.entries.concat(inherited.entries)
        end
      end
      @wrapped_declarations
    end

    def lock_wrapped_schema!
      @wrapped_schema_locked = true
      wrapped_declarations.entries.freeze
      wrapped_declarations.defaults.freeze
      lock_parameters!
    end

    def field(type, name = nil, options = {}, &block)
      raise SchemaError, 'wrapper schema is already in use' if @wrapped_schema_locked
      wrapped_declarations.field(type, name, options, &block)
    end

    def skip(name = nil, options = {}, &block); field(:skip, name, options, &block); end

    def endian(order = nil)
      raise SchemaError, 'wrapper schema is already in use' if order && @wrapped_schema_locked
      wrapped_declarations.endian(order)
    end

    def overflow(policy = nil)
      raise SchemaError, 'wrapper schema is already in use' if policy && @wrapped_schema_locked
      wrapped_declarations.overflow(policy)
    end

    def hide(*names)
      raise SchemaError, 'wrapper schema is already in use' if !names.empty? && @wrapped_schema_locked
      wrapped_declarations.hide(*names)
    end

    def descriptor(options = {}, defaults = {})
      effective = prepare_parameters(options)
      unless wrapped_declarations.entries.empty?
        @wrapped_type ||= wrapped_declarations.to_object
        if effective.key?(:type) && !effective[:type].equal?(@wrapped_type)
          raise SchemaError, 'an inline wrapper cannot also declare type'
        end
        options = options.merge(:type => @wrapped_type)
      end
      defaults = descriptor_resolution_defaults(defaults)
      result = if parameter_names.empty?
        BinData.type(type_spec, options, defaults)
      else
        ParameterizedType.new(self, options, defaults)
      end
      lock_wrapped_schema!
      result
    end

    def method_missing(type, *args, &block)
      return super unless BinData.known_type?(type, type_resolution_defaults)
      raise ArgumentError, 'a wrapper declaration expects a name and optional options' if args.length > 2
      field(type, args[0], args[1] || {}, &block)
    end

    def respond_to_missing?(type, include_private = false)
      BinData.known_type?(type, type_resolution_defaults) || super
    end
  end

  class Wrapper < Scalar
    def initialize(*args)
      if (args.length == 2 || args.length == 3) && args[0].is_a?(::Hash) && args[1].is_a?(::Hash)
        super(args[1], nil, args[2])
        assign(args[0])
      else
        super(*args)
      end
    end

    def __wrapped_descriptor
      result = @descriptor
      result = result.type while result.is_a?(ParameterizedType)
      result
    end

    def [](*args); value.__send__(:[], *args); end
    def []=(*args)
      raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
      result = value.__send__(:[]=, *args)
      @assigned = true
      result
    end

    def clear?
      return false if @assigned
      !@materialized || !@value.respond_to?(:clear?) || @value.clear?
    end

    def method_missing(name, *args, &block)
      if args.empty? && !block && self.class.parameter_names.include?(name)
        return eval_parameter(name)
      end
      if args.empty? && !block && parent && parent.respond_to?(name)
        return parent.__send__(name)
      end
      return super if @evaluating
      child = value
      if child.respond_to?(name)
        if name.to_s.end_with?('=')
          raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
          result = child.__send__(name, *args, &block)
          @assigned = true
          return result
        end
        return child.__send__(name, *args, &block)
      end
      super
    end

    def respond_to_missing?(name, include_private = false)
      return true if self.class.parameter_names.include?(name) || super
      !@evaluating && value.respond_to?(name, include_private)
    end
  end

  class Buffer < Wrapper
    type_spec :buffer
    extend WrappedTypeDeclarations

    # Measure the child without applying the enclosing fixed-length region.
    # This remains useful when the assigned child is too large for the buffer.
    def raw_num_bytes(limits = {})
      context = Context.new(limits)
      writer = Writer.new(context)
      with_scalar_layout(writer) do
        with_scalar_context(context) do
          child = __wrapped_descriptor.type
          context.record { child.write_checked(self, raw_value, writer, context) }
        end
      end
      writer.bytes.bytesize
    end

    private

    def do_num_bytes
      Layout.number(self, __wrapped_descriptor, :length, EncodeError)
    end
  end

  class Rest < Wrapper
    type_spec :rest
  end

  class CountBytesRemaining < Scalar
    type_spec :count_bytes_remaining
  end
end
