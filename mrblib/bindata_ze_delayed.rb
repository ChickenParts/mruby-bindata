# Deferred fields retain only a bounded cursor capability and their typed value.
module BinData
  module DeferredIO
    module ClassMethods
      def auto_call_delayed_io(enabled = true)
        raise SchemaError, 'schema is already in use' if @schema_locked || @parameters_locked
        raise SchemaError, 'auto_call_delayed_io expects true or false' unless enabled == true || enabled == false
        @auto_delayed_io = enabled
      end

      def auto_call_delayed_io?
        return @auto_delayed_io unless @auto_delayed_io.nil?
        superclass.respond_to?(:auto_call_delayed_io?) && superclass.auto_call_delayed_io?
      end
    end

    class Operation
      attr_reader :jobs, :validations, :automatic, :layouts, :positions

      def initialize(owner, cursor, mode)
        @owner, @cursor, @mode = owner, cursor, mode
        @automatic = owner.class.respond_to?(:auto_call_delayed_io?) && owner.class.auto_call_delayed_io?
        @jobs, @validations, @layouts, @positions = [], [], [], []
      end

      def process(cursor = @cursor, region_only = false)
        cursor.align_byte if @mode == :write && !@jobs.empty?
        index = 0
        while index < @jobs.length
          job = @jobs[index]
          if job.mode == @mode && (!region_only || job.reference.contains_cursor?(cursor))
            job.run if @automatic && job.pending?
          end
          index += 1
        end
        advance(cursor)
      end

      def advance(cursor)
        finish = cursor.absolute_offset
        @jobs.each do |job|
          next unless job.mode == @mode && job.complete? && job.reference.contains_cursor?(cursor)
          finish = job.end_offset if job.end_offset > finish
        end
        origin = cursor.instance_variable_get(:@start)
        cursor.seek(finish - origin) if finish > cursor.absolute_offset
      end

      def validate
        previous = @owner.instance_variable_get(:@layout_frame)
        if @owner.is_a?(Record) && previous.nil?
          @owner.instance_variable_set(:@layout_frame, @owner.instance_variable_get(:@layout_result))
        end
        begin
          index = 0
          while index < @validations.length
            @validations[index].call
            index += 1
          end
        ensure
          @owner.instance_variable_set(:@layout_frame, previous) if @owner.is_a?(Record)
        end
      end

      def rollback_layout
        @layouts.reverse_each { |object, layout| object.instance_variable_set(:@layout_result, layout) }
        @positions.reverse_each { |object, position| object.instance_variable_set(:@last_position, position) }
      end
    end

    def self.operation(context)
      operation_context(context).instance_variable_get(:@deferred_operation)
    end

    def self.operation_context(context)
      context.respond_to?(:__transform_root_context) ? context.__transform_root_context : context
    end

    def self.with_operation(owner, cursor, mode)
      context = cursor.context
      return yield if operation(context)
      state = Operation.new(owner, cursor, mode)
      storage = operation_context(context)
      storage.instance_variable_set(:@deferred_operation, state)
      previous_context = owner.instance_variable_get(:@active_context)
      owner.instance_variable_set(:@active_context, context)
      begin
        result = yield
        state.process
        state.validate
        result
      rescue StandardError => error
        state.rollback_layout
        raise error
      ensure
        storage.instance_variable_set(:@deferred_operation, nil)
        owner.instance_variable_set(:@active_context, previous_context)
      end
    end

    def self.validate(context, &block)
      state = operation(context)
      state && !state.jobs.empty? ? state.validations << block : block.call
    end

    def self.track_layout(context, owner, previous)
      state = operation(context)
      state.layouts << [owner, previous] if state
    end

    def self.track_position(context, value)
      state = operation(context)
      state.positions << [value, value.instance_variable_get(:@last_position)] if state
    end

    def self.register(job)
      job.reference.context.deferred_task
      state = operation(job.reference.context)
      state.jobs << job if state
      job.automatic = state && state.automatic
      job
    end

    def self.finish_region(cursor)
      state = operation(cursor.context)
      state.process(cursor, true) if state && state.automatic
    end
  end

  class DelayedJob
    attr_reader :reference, :mode, :end_offset
    attr_accessor :automatic

    def initialize(value, reference)
      @value, @reference, @mode = value, reference, reference.mode
      @state = :pending
      @end_offset = reference.start
      @captured_depth = reference.context.limits[:max_depth] - reference.context.remaining_depth
    end

    def pending?; @state == :pending; end
    def complete?; @state == :complete; end
    def running?; @state == :running; end

    def run(force = false)
      raise SchemaError, 'cyclic delayed I/O dependency' if running?
      return @value if complete? && !force
      @reference.context.deferred_task unless pending?
      previous_state = @state
      previous_value = @value.instance_variable_get(:@value)
      previous_materialized = @value.instance_variable_get(:@materialized)
      previous_assigned = @value.instance_variable_get(:@assigned)
      @state = :running
      begin
        target, result = nil, nil
        @reference.context.with_deferred_depth(@captured_depth) do
          @value.__with_read_fields(@mode) do
            target = @value.__target(@mode)
            result = @reference.with_offset(target) do |cursor|
              @value.__perform(@mode, cursor)
            end
          end
        end
        @end_offset = result[1]
        DeferredIO.track_position(@reference.context, @value)
        @value.__record_position(target)
        @state = :complete
        @value
      rescue StandardError => error
        if @mode == :read
          @value.instance_variable_set(:@value, previous_value)
          @value.instance_variable_set(:@materialized, previous_materialized)
          @value.instance_variable_set(:@assigned, previous_assigned)
        end
        @state = previous_state == :complete ? :complete : :failed
        raise error
      end
    end
  end

  class DelayedValue
    include Parameterized
    attr_reader :descriptor

    def initialize(descriptor, owner)
      @descriptor = descriptor
      __bind(owner)
      @materialized = false
      @assigned = false
    end

    def type_context; @active_context || (@parent && @parent.type_context) || Context.new({}); end
    def active_type_context; @active_context || (@parent && @parent.active_type_context); end
    def default_copy_context
      active = active_type_context
      active ? Context.new(active.limits.merge(:max_depth => active.remaining_depth, :max_total_elements => active.remaining_elements)) : Context.new({})
    end
    def copy_type_default(value, context = nil); CompoundValues.copy(value, context || default_copy_context); end
    def defer_type_validation(descriptor, value, scope = self)
      DeferredIO.validate(type_context) { descriptor.check_value(scope, value, DecodeError) }
    end
    def eval_parameter(name, overrides = nil); @parent.eval_parameter(name, overrides); end
    def evaluate_parameter(expression, overrides = nil); @parent.evaluate_parameter(expression, overrides); end
    def __layout_origin_bit; @parent.respond_to?(:__layout_origin_bit) ? @parent.__layout_origin_bit : 0; end

    def value
      if @read_job && @read_job.automatic && (@read_job.pending? || @read_job.running?)
        @read_job.run
      end
      raw = raw_value
      @descriptor.type.expose(raw, self)
    end

    def assign(value)
      raise ArgumentError, 'computed values are read-only' if @descriptor.type.computed?
      value = value.snapshot if value.is_a?(DelayedValue) || value.is_a?(Scalar)
      @value = @descriptor.type.assign(@value, value, self)
      @assigned = @materialized = true
      self
    end
    def value=(value); assign(value); end

    def clear
      @value = @read_job = @write_job = @position_override = @last_position = nil
      @materialized = @assigned = false
      self
    end
    def clear?; !@assigned; end
    def snapshot; snapshot_with_context(type_context); end
    def snapshot_with_context(context); CompoundValues.snapshot(value, context); end
    def copy_with_context(context)
      context.record do
        result = DelayedValue.new(@descriptor, @parent)
        result.assign(CompoundValues.copy(@value, context)) if @materialized && !@descriptor.type.computed?
        result.abs_offset = @position_override unless @position_override.nil?
        result
      end
    end

    def read_now!
      raise CapabilityError, 'delayed value has no input cursor' unless @read_job
      @read_job.run(true)
      self
    end
    def write_now!
      raise CapabilityError, 'delayed value has no output cursor' unless @write_job
      @write_job.run(true)
      self
    end

    def abs_offset
      @position_override || @last_position || __target(:read)
    end
    def abs_offset=(position)
      unless position.is_a?(::Integer) && position >= 0
        raise ArgumentError, 'delayed offset must be a nonnegative Integer'
      end
      @position_override = position
    end
    def rel_offset; abs_offset; end

    def to_binary_s(limits = {})
      context = Context.new(limits)
      writer = Writer.new(context)
      DeferredIO.with_operation(self, writer, :write) do
        @descriptor.type.write_checked(self, raw_value, writer, context)
      end
      writer.bytes
    end
    def num_bytes(limits = {}); to_binary_s(limits).bytesize; end
    def to_i; value.to_i; end
    def to_s; value.to_s; end
    def inspect; "#<BinData::DelayedValue: #{snapshot.inspect}>"; end
    def ==(other); Codec.values_equal?(value, other.respond_to?(:snapshot) ? other.snapshot : other); end

    def method_missing(name, *args, &block)
      target = delegation_target(name)
      return target.__send__(name, *args, &block) if target
      raise NoMethodError, "undefined method #{name} for delayed value"
    end
    def respond_to_missing?(name, include_private = false)
      !delegation_target(name, include_private).nil?
    end

    def __arm(cursor)
      job = DeferredIO.register(DelayedJob.new(self, cursor.position_reference))
      cursor.is_a?(Reader) ? @read_job = job : @write_job = job
      self
    end
    def __pending_read?; @read_job && !@read_job.complete? && !@read_job.running?; end
    def __current_value; @descriptor.type.expose(raw_value, self); end
    # Delayed decoding still uses received count/offset fields. Their computed
    # expressions are checked after the payload pass, as with sequential reads.
    def __with_read_fields(mode)
      return yield unless mode == :read
      changed, seen, owner = [], [], @parent
      begin
        while owner
          raise SchemaError, 'cyclic delayed parent scope' if seen.any? { |item| item.equal?(owner) }
          seen << owner
          if owner.is_a?(Record)
            changed << [owner, owner.instance_variable_get(:@deferred_reading)]
            owner.instance_variable_set(:@deferred_reading, true)
          end
          owner = owner.instance_variable_get(:@parent)
        end
        yield
      ensure
        changed.reverse_each { |item, previous| item.instance_variable_set(:@deferred_reading, previous) }
      end
    end
    def __target(mode)
      return @position_override unless @position_override.nil?
      key = mode == :write && @descriptor.options.key?(:write_abs_offset) ? :write_abs_offset : :read_abs_offset
      position = @parent.evaluate_parameter(@descriptor.options[key])
      unless position.is_a?(::Integer) && position >= 0
        raise(mode == :read ? DecodeError : EncodeError, 'delayed offset must be a nonnegative Integer')
      end
      position
    end

    def __record_position(position)
      @last_position = position
      if @layout_owner
        @layout_owner.__send__(:set_deferred_field_position, @layout_key, position * 8)
      end
    end
    def __layout_target(owner, key)
      @layout_owner, @layout_key = owner, key
      self
    end

    def __perform(mode, cursor)
      previous = @active_context
      @active_context = cursor.context
      begin
        if mode == :read
          old_value, old_materialized, old_assigned = @value, @materialized, @assigned
          begin
            @value = @descriptor.type.read_checked(self, cursor, cursor.context)
            @materialized = @assigned = true
            @descriptor.__check_completed(@parent, self, DecodeError)
          rescue StandardError => error
            @value, @materialized, @assigned = old_value, old_materialized, old_assigned
            raise error
          end
        else
          @descriptor.__check_completed(@parent, self, EncodeError)
          @descriptor.type.write_checked(self, raw_value, cursor, cursor.context)
        end
      ensure
        @active_context = previous
      end
    end

    private

    # A standalone wrapper delegates to this value and a compound child may
    # delegate back to it. Inspect ancestor declarations without a reciprocal
    # respond_to? query, and guard child capability probes against that cycle.
    def delegation_target(name, include_private = false)
      return nil if @delegating || @evaluating
      @delegating = true
      begin
        child = value
        return child if child.respond_to?(name, include_private)
        owner, seen = @parent, []
        while owner
          break if seen.any? { |item| item.equal?(owner) }
          seen << owner
          schema = owner.instance_variable_get(:@parameter_schema)
          return owner if owner.class.method_defined?(name) ||
            (include_private && owner.class.private_method_defined?(name)) ||
            (schema && schema.parameter_names.include?(name))
          owner = owner.instance_variable_get(:@parent)
        end
        nil
      ensure
        @delegating = false
      end
    end

    def raw_value
      if @descriptor.type.computed? && !(@read_job && @read_job.running?)
        return @descriptor.type.computed_value(self)
      end
      if @materialized
        validation = Context.new(type_context.limits)
        @value = @descriptor.type.normalize_cached(@value, self, validation)
        return @value
      end
      raise SchemaError, 'cyclic delayed value default' if @evaluating
      @evaluating = true
      begin
        @value = @descriptor.type.default(self)
        @materialized = true
        @value
      ensure
        @evaluating = false
      end
    end
  end

  class DelayedType < Type
    def initialize(options, defaults, depth)
      super(:delayed_io, options, [:type, :read_abs_offset, :write_abs_offset])
      raise SchemaError, 'delayed_io requires type and read_abs_offset' unless @options.key?(:type) && @options.key?(:read_abs_offset)
      raise SchemaError, 'delayed_io does not accept computed value' if @options.key?(:value)
      [:read_abs_offset, :write_abs_offset].each do |key|
        Layout.validate_expression(@options[key], key) if @options.key?(key)
      end
      @type = BinData.type(@options[:type], {}, defaults, depth + 1)
      @options[:type] = @type
      if @type.computed? && @options.key?(:initial_value)
        raise SchemaError, 'a computed delayed child cannot also have an initial_value'
      end
      finish
    end

    # Offsets and child sizes may depend on later header fields; resolution is
    # deliberately deferred until the explicit or automatic pass.
    def validate_references(seen, names)
      common = @options[:onlyif]
      if common.is_a?(Symbol) && names.include?(common) && !seen[common]
        raise SchemaError, 'onlyif must refer to an earlier field'
      end
    end
    def validate_owner_references(owner); end

    def default_value(owner, context = nil); DelayedValue.new(self, owner); end
    def normalize(value, owner)
      return value.__bind(owner) if value.is_a?(DelayedValue) && value.descriptor.equal?(self)
      DelayedValue.new(self, owner).assign(value)
    end
    def normalize_cached(value, owner, context = nil); normalize(value, owner); end
    def assign(current, value, owner)
      if value.is_a?(DelayedValue) && value.descriptor.equal?(self)
        return value.copy_with_context(owner.default_copy_context).__bind(owner)
      end
      current = normalize_cached(current, owner) if current.is_a?(DelayedValue)
      (current || DelayedValue.new(self, owner)).assign(value)
    end
    def read(owner, reader, context); DelayedValue.new(self, owner).__arm(reader); end
    def write(owner, value, writer, context); normalize_cached(value, owner).__arm(writer); end
    def check_value(owner, value, error_class)
      return if value.is_a?(DelayedValue) && value.__pending_read?
      __check_completed(owner, value, error_class)
    end
    def __check_completed(owner, value, error_class)
      return unless @options.key?(:assert)
      expected = @options[:assert]
      actual = value.is_a?(DelayedValue) ? value.__current_value : value
      valid = Expressions.callable?(expected) ? Expressions.evaluate(expected, owner, actual) : Codec.values_equal?(actual, expected)
      raise error_class, 'delayed field assertion failed' unless valid
    end
  end

  class DelayedIO < Wrapper
    extend WrappedTypeDeclarations
    type_spec :delayed_io
    def read_now!; value.read_now!; self; end
    def write_now!; value.write_now!; self; end
    def abs_offset; value.abs_offset; end
    def abs_offset=(position); value.abs_offset = position; end
    def rel_offset; value.rel_offset; end
    def num_bytes(limits = {}); value.num_bytes(limits); end
  end

  register_descriptor(:delayed_io) { |options, defaults, depth| DelayedType.new(options, defaults, depth) }
  Record.extend(DeferredIO::ClassMethods)
  Scalar.extend(DeferredIO::ClassMethods)
end
