# Bounded transformation layers. The child describes decoded bytes; its parent
# cursor describes encoded bytes. Each layer uses a separate logical origin.
module BinData
  module IO
    class Transform
      class << self
        def transform_changes_stream_length!
          @changes_stream_length = true
        end

        def changes_stream_length?
          @changes_stream_length || (superclass.respond_to?(:changes_stream_length?) && superclass.changes_stream_length?)
        end
      end

      def initialize
        @chain_io = nil
        @transform_used = false
      end

      def before_transform; end
      def after_read_transform; end
      def after_write_transform; end

      # Stateful transforms belong to one operation. A factory must return a
      # fresh instance, including after an earlier operation failed.
      def prepend_to_chain(chain)
        raise SchemaError, 'transform factory must return a fresh instance' if @transform_used || @chain_io
        @transform_used = true
        @chain_io = chain
        before_transform
        self
      end

      def __detach_transform
        @chain_io = nil
      end

      def changes_stream_length?; !!self.class.changes_stream_length?; end
      def seekable?; !changes_stream_length? && chain_seekable?; end

      def num_bytes_remaining
        raise CapabilityError, 'remaining decoded size is unknown for a length-changing transform' if changes_stream_length?
        chain_num_bytes_remaining
      end

      def offset; chain_offset; end

      def skip(count)
        raise CapabilityError, 'skip decoded bytes through the section reader' if changes_stream_length?
        chain_skip(count)
      end

      def seek_abs(position)
        raise CapabilityError, 'a length-changing transform cannot seek in decoded bytes' if changes_stream_length?
        chain_seek_abs(position)
      end

      def read(count); chain_read(count); end
      def write(bytes); chain_write(bytes); end

      private

      def transform_chain
        raise CursorError, 'transform is not attached to an active section' unless @chain_io
        @chain_io
      end

      def create_empty_binary_string; ''.b; end
      def chain_seekable?; transform_chain.seekable?; end
      def chain_num_bytes_remaining; transform_chain.num_bytes_remaining; end
      def chain_offset; transform_chain.offset; end
      def chain_skip(count); transform_chain.skip(count); end
      def chain_seek_abs(position); transform_chain.seek_abs(position); end
      def chain_read(count = nil); transform_chain.read(count); end
      def chain_write(bytes); transform_chain.write(bytes); end

      # A custom provider can check before allocating an intermediate output.
      # Returned read strings are checked again before the library retains them.
      def check_decoded_bytes(count); transform_chain.budget.check_decoded(count); end
      def check_encoded_bytes(count); transform_chain.budget.check_encoded(count); end
    end
  end

  module Transform
    class Identity < IO::Transform; end

    class Xor < IO::Transform
      def initialize(key)
        super()
        unless key.is_a?(::Integer) && key >= 0 && key <= 255
          raise ArgumentError, 'Xor key must be an Integer in 0..255'
        end
        @key = key
      end

      def read(count)
        bytes = chain_read(count)
        return nil if bytes.nil?
        check_decoded_bytes(bytes.bytesize)
        xor_bytes(bytes)
      end

      def write(bytes)
        check_encoded_bytes(bytes.bytesize)
        chain_write(xor_bytes(bytes))
      end

      private

      def xor_bytes(bytes)
        result = ''.b
        bytes.each_byte { |byte| result << (byte ^ @key).chr.b }
        result
      end
    end
  end

  # Transformation work shares the enclosing operation's counters. Bytes are
  # cumulative, including nested layers, revisits, and initialization/finalizers.
  class SectionBudget
    attr_reader :context, :encoded_bytes, :decoded_bytes
    attr_accessor :preserves_length

    def initialize(context, direction, encoded_length = nil)
      @context = context.respond_to?(:__transform_root_context) ? context.__transform_root_context : context
      @direction, @encoded_length = direction, encoded_length
      @encoded_bytes = @decoded_bytes = 0
      @write_input_length = nil
    end

    def prepare_write(length)
      @write_input_length = length
    end

    def check_count(count)
      unless count.is_a?(::Integer) && count >= 0
        raise ArgumentError, 'transform byte count must be a nonnegative Integer'
      end
    end

    def capacity(length)
      (length > 0 ? length : 1) * @context.limits[:max_transform_ratio]
    end

    def check_encoded(count)
      check_count(count)
      @context.check_transform(:encoded, count)
      @context.check_transform(:work, count)
      if @direction == :write && !@write_input_length.nil? && count > capacity(@write_input_length) - @encoded_bytes
        raise LimitError, 'transform output expansion ratio exceeded'
      end
    end

    def consume_encoded(count)
      check_encoded(count)
      @context.consume_transform(:encoded, count)
      @context.consume_transform(:work, count)
      @encoded_bytes += count
    end

    def check_decoded(count)
      check_count(count)
      @context.check_transform(:decoded, count)
      @context.check_transform(:work, count)
      if @direction == :read && @preserves_length && count > 0 && @context.limits[:max_transform_ratio] == 0
        raise LimitError, 'transform decoded expansion ratio exceeded'
      end
      if @direction == :read && !@preserves_length && !@encoded_length.nil? && count > capacity(@encoded_length) - @decoded_bytes
        raise LimitError, 'transform decoded expansion ratio exceeded'
      end
    end

    def consume_decoded(count)
      check_decoded(count)
      if @direction == :read && count > capacity(@encoded_bytes) - @decoded_bytes
        raise LimitError, 'transform decoded expansion ratio exceeded'
      end
      @context.consume_transform(:decoded, count)
      @context.consume_transform(:work, count)
      @decoded_bytes += count
    end

    def step
      @context.consume_transform(:work, 1)
    end
  end

  # The child writer stages decoded bytes before the transform sees them. Its
  # byte checks charge the same global context and decoded-work allowance before
  # each allocation. Nested staging does not charge an outer section twice.
  class SectionWriteContext < Context
    attr_reader :limits

    def initialize(context, budget)
      @base = context.respond_to?(:__transform_root_context) ? context.__transform_root_context : context
      @limits, @budget = @base.limits, budget
    end

    def __transform_root_context; @base; end
    def bytes; @base.bytes; end
    def seeks; @base.seeks; end
    def check_bytes(count)
      @base.check_bytes(count)
      @budget.check_decoded(count)
    end
    def consume_bytes(count)
      check_bytes(count)
      @base.consume_bytes(count)
      @budget.consume_decoded(count)
    end
    def check_output_extent(extent)
      unless extent.is_a?(::Integer) && extent >= 0
        raise EncodeError, 'decoded extent must be a nonnegative Integer'
      end
      if extent > @limits[:max_transform_decoded_bytes]
        raise LimitError, 'max_transform_decoded_bytes exceeded'
      end
    end
    def output_extent_limit; @limits[:max_transform_decoded_bytes]; end
    def check_array(count); @base.check_array(count); end
    def array(count); @base.array(count); end
    def remaining_elements; @base.remaining_elements; end
    def remaining_depth; @base.remaining_depth; end
    def seek; @base.seek; end
    def reserve_seeks(count); @base.reserve_seeks(count); end
    def with_deferred_depth(depth); @base.with_deferred_depth(depth) { yield }; end
    def record; @base.record { yield }; end
    def check_transform(kind, count); @base.check_transform(kind, count); end
    def consume_transform(kind, count); @base.consume_transform(kind, count); end
    def transform_count(kind); @base.transform_count(kind); end
    def deferred_task; @base.deferred_task; end
    def scan_byte; @base.scan_byte; end
  end

  class SectionScope
    attr_reader :parent
    def initialize(parent)
      @parent = parent
    end
    def index; @parent.respond_to?(:index) ? @parent.index : nil; end
    def __layout_boundary?; true; end
    def __layout_origin_bit; 0; end
    def evaluate_parameter(expression, overrides = nil)
      if overrides
        raise SchemaError, 'parameter evaluation overrides must be a Hash' unless overrides.is_a?(::Hash)
        return ExpressionScope.new(self, overrides).evaluate_parameter(expression)
      end
      if Expressions.callable?(expression)
        Expressions.evaluate(expression, self)
      elsif expression == :parent
        @parent
      elsif expression == :index
        index
      elsif expression.is_a?(Symbol)
        @parent.evaluate_parameter(expression)
      else
        expression
      end
    end
    def eval_parameter(name, overrides = nil); @parent.eval_parameter(name, overrides); end
    def element_scope(index); ElementScope.new(self, index); end
    def __can_resolve_parameter_name?(name)
      name == :parent || name == :index || @parent.__can_resolve_parameter_name?(name)
    end
    def type_context; @parent.type_context; end
    def active_type_context; @parent.active_type_context; end
    def copy_type_default(value, context = nil); @parent.copy_type_default(value, context); end
    def default_copy_context; @parent.default_copy_context; end
    def defer_type_validation(descriptor, value, scope = self)
      @parent.defer_type_validation(descriptor, value, scope)
    end
    def method_missing(name, *args, &block)
      return @parent.__send__(name, *args, &block) if @parent.respond_to?(name)
      super
    end
    def respond_to_missing?(name, include_private = false)
      @parent.respond_to?(name, include_private) || super
    end
  end

  # Only the bounded cursor interface reaches a custom transform. The caller's
  # original stream is never exposed, and all raw movement stays in this region.
  class SectionChain
    attr_reader :budget, :initial_remaining

    def initialize(cursor, budget, direction)
      @cursor, @budget, @direction = cursor, budget, direction
      @origin, @local_origin = cursor.absolute_offset, cursor.offset
      @initial_remaining = cursor.bounded? ? cursor.remaining : nil
    end

    def offset; @cursor.absolute_offset - @origin; end
    def seekable?; @cursor.seekable?; end
    def num_bytes_remaining; @cursor.remaining; end
    def at_end?; @cursor.at_end?; end

    def read(count = nil)
      raise CapabilityError, 'write transforms cannot read their output cursor' unless @direction == :read
      count = num_bytes_remaining if count.nil?
      @budget.check_count(count)
      @budget.step
      return ''.b if count == 0
      return nil if @cursor.bounded? && @cursor.remaining == 0
      @budget.check_encoded(count)
      before = offset
      begin
        @cursor.read(count)
      rescue TruncatedError => error
        # Reader#read is exact. Translate only an observed clean EOF to the
        # transform convention; a partial read still reports truncation.
        if offset == before
          begin
            return nil if @cursor.eof?
          rescue CapabilityError
            # A provider-raised truncation is not proof of source exhaustion.
          end
        end
        raise error
      ensure
        consumed = offset - before
        @budget.consume_encoded(consumed) if consumed > 0
      end
    end

    def write(bytes)
      raise CapabilityError, 'read transforms cannot write their input cursor' unless @direction == :write
      raise EncodeError, 'transform output must be a String' unless bytes.is_a?(::String)
      @budget.step
      @budget.check_encoded(bytes.bytesize)
      before = offset
      begin
        @cursor.write(bytes)
      ensure
        consumed = offset - before
        @budget.consume_encoded(consumed) if consumed > 0
      end
    end

    def skip(count)
      @budget.check_count(count)
      if @direction == :write
        seek_abs(offset + count)
      else
        left = count
        while left > 0
          chunk = left > 4096 ? 4096 : left
          raise TruncatedError, 'unexpected EOF while skipping transformed input' if read(chunk).nil?
          left -= chunk
        end
      end
      count
    end

    def seek_abs(position)
      @budget.check_count(position)
      if !@initial_remaining.nil? && position > @initial_remaining
        raise CursorError, 'transform seek is outside its encoded region'
      end
      @budget.step
      @cursor.seek(@local_origin + position)
      position
    end
  end

  class SectionReadSource
    attr_reader :pos

    def initialize(transform, chain, budget, decoded_length)
      @transform, @chain, @budget = transform, chain, budget
      @pos = 0
      @size = decoded_length
      @size = chain.initial_remaining if @size.nil? && !transform.changes_stream_length?
    end

    def size; @size; end

    def read(count)
      @budget.check_decoded(count)
      @budget.step
      before = @chain.offset
      bytes = @transform.read(count)
      if bytes.nil? || bytes == ''
        if !@transform.changes_stream_length? && !@chain.at_end?
          raise DecodeError, 'length-preserving transform returned premature EOF'
        end
        return bytes
      end
      unless bytes.is_a?(::String) && bytes.bytesize <= count
        raise DecodeError, 'transform read(n) must return at most n bytes'
      end
      if !@transform.changes_stream_length? && @chain.offset - before != bytes.bytesize
        raise DecodeError, 'transform changed length without declaring it'
      end
      @budget.consume_decoded(bytes.bytesize)
      @pos += bytes.bytesize
      bytes.b
    end
  end

  class SeekableSectionReadSource < SectionReadSource
    def seek(position, whence)
      raise ArgumentError, 'transformed source requires absolute seeks' unless whence == 0
      @budget.step
      @transform.seek_abs(position)
      raise DecodeError, 'transform seek reached the wrong offset' unless @chain.offset == position
      @pos = position
      0
    end
  end

  # A section field retains its encoded size even when its decoded child is a
  # String or Record. Snapshots expose only the child, as upstream Section does.
  class SectionValue
    attr_reader :descriptor, :parent

    def initialize(descriptor, parent, raw, assigned = false)
      @descriptor, @parent, @raw, @assigned = descriptor, parent, raw, assigned
    end

    def bind(parent)
      @parent = parent
      self
    end

    def __raw_value
      scope = @descriptor.scope(@parent)
      @raw = if @descriptor.type.computed?
        @descriptor.type.computed_value(scope)
      else
        @descriptor.type.normalize_cached(@raw, scope, Context.new(@parent.type_context.limits))
      end
      @raw
    end

    def value; @descriptor.type.expose(__raw_value, @descriptor.scope(@parent)); end
    def value=(value); assign(value); end

    def assign(value)
      raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
      value = value.snapshot if value.is_a?(SectionValue) || value.is_a?(Scalar)
      @raw = @descriptor.type.assign(@raw, value, @descriptor.scope(@parent))
      @assigned = true
      self
    end

    def clear
      @raw = @descriptor.type.default(@descriptor.scope(@parent))
      @assigned = false
      self
    end

    def clear?
      !@assigned && (!@raw.respond_to?(:clear?) || @raw.clear?)
    end

    def snapshot; snapshot_with_context(@parent.type_context); end
    def snapshot_with_context(context); CompoundValues.snapshot(value, context); end
    def copy_with_context(context)
      context.record { SectionValue.new(@descriptor, @parent, CompoundValues.copy(__raw_value, context), @assigned) }
    end

    def to_binary_s(limits = {})
      context = Context.new(@parent.type_context.limits.merge(limits))
      writer = Writer.new(context)
      DeferredIO.with_operation(@parent, writer, :write) do
        @descriptor.write(@parent, self, writer, context)
      end
      writer.bytes
    end

    def num_bytes(limits = {})
      @descriptor.encoded_num_bytes(@parent, self, limits)
    end

    def read(source, limits = {}, &block)
      read_object(source, limits, false, &block)
    end
    def read_exact(source, limits = {}, &block)
      read_object(source, limits, true, &block)
    end

    def write(stream, limits = {}, &block)
      object = standalone_object
      object.assign(snapshot)
      object.write(stream, limits, &block)
      self
    end

    def [](key); value[key]; end
    def []=(*args)
      raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
      @assigned = true
      value.__send__(:[]=, *args)
    end
    def to_i
      result = value
      raise TypeError, 'this section does not contain an Integer' unless result.is_a?(::Integer)
      result
    end
    def to_s; value.to_s; end
    def inspect; "#<BinData::SectionValue: #{value.inspect}>"; end
    def ==(other)
      other = other.snapshot if other.is_a?(SectionValue) || other.is_a?(Scalar)
      Codec.values_equal?(value, other)
    end
    def coerce(other)
      result = value
      raise TypeError, 'this section does not contain a number' unless result.is_a?(::Numeric)
      [other, result]
    end
    def method_missing(name, *args, &block)
      child = value
      if child.respond_to?(name)
        if name.to_s.end_with?('=')
          raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
          @assigned = true
        end
        return child.__send__(name, *args, &block)
      end
      super
    end
    def respond_to_missing?(name, include_private = false)
      value.respond_to?(name, include_private) || super
    end

    private

    def standalone_object; Section.new(@descriptor.options, @parent); end
    def read_object(source, limits, exact, &block)
      object = standalone_object
      exact ? object.read_exact(source, limits, &block) : object.read(source, limits, &block)
      @raw = object.__send__(:raw_value).__raw_value
      @assigned = true
      self
    end
  end

  class SectionType < Type
    def initialize(options, defaults, depth)
      super(:section, options, [:type, :transform, :length, :decoded_length])
      raise SchemaError, 'section requires type and transform' unless @options[:type] && @options.key?(:transform)
      if @options.key?(:value)
        raise SchemaError, 'section uses its child computed value, not a wrapper value option'
      end
      factory = @options[:transform]
      unless Expressions.callable?(factory) || factory.is_a?(Symbol)
        raise SchemaError, 'section transform must be a callable factory or parameter Symbol'
      end
      @type = BinData.type(@options[:type], {}, defaults, depth + 1)
      @options[:type] = @type
      if @type.computed? && @options.key?(:initial_value)
        raise SchemaError, 'a computed section cannot also have an initial_value'
      end
      finish
    end

    def validate_references(seen, names)
      super
      [:decoded_length, :transform].each do |key|
        expression = @options[key]
        if expression.is_a?(Symbol) && names.include?(expression) && !seen[expression]
          raise SchemaError, "#{key} must refer to an earlier field"
        end
      end
      if @options.key?(:decoded_length)
        Layout.validate_expression(@options[:decoded_length], :decoded_length)
      end
    end

    def validate_owner_references(owner)
      super
      [:decoded_length, :transform].each do |key|
        expression = @options[key]
        if expression.is_a?(Symbol) && !owner.__can_resolve_parameter_name?(expression)
          raise SchemaError, "unknown #{key} parameter or field #{expression}"
        end
      end
    end

    def scope(owner); SectionScope.new(owner); end
    def default_value(owner, context = nil)
      context ||= owner.type_context
      context.record { SectionValue.new(self, owner, @type.default(scope(owner), context)) }
    end
    def normalize(value, owner)
      value = value.snapshot if value.is_a?(SectionValue) || value.is_a?(Scalar)
      SectionValue.new(self, owner, @type.normalize(value, scope(owner)), true)
    end
    def normalize_cached(value, owner, context = nil)
      value.is_a?(SectionValue) && value.descriptor.equal?(self) ? value.bind(owner) : normalize(value, owner)
    end
    def expose(value, owner)
      proxy = normalize_cached(value, owner)
      owner.is_a?(Section) && owner.parent.nil? ? proxy.value : proxy
    end
    def assign(current, value, owner)
      if current.is_a?(SectionValue) && current.descriptor.equal?(self)
        current.bind(owner).assign(value)
      else
        normalize(value, owner)
      end
    end
    def computed?; @type.computed?; end
    def computed_value(owner); SectionValue.new(self, owner, @type.computed_value(scope(owner))); end

    def encoded_num_bytes(owner, value, limits = {})
      context = Context.new(owner.type_context.limits.merge(limits))
      writer = Writer.new(context)
      DeferredIO.with_operation(owner, writer, :write) { write(owner, value, writer, context, true) }
      writer.bytes.bytesize
    end

    def read(owner, reader, context)
      context.record do
        encoded_length = @options.key?(:length) ? length(owner, :length) : nil
        decoded_length = @options.key?(:decoded_length) ? length(owner, :decoded_length) : nil
        budget = SectionBudget.new(context, :read, encoded_length)
        transform = transform_for(owner)
        budget.preserves_length = !transform.changes_stream_length?
        if transform.changes_stream_length? && encoded_length.nil?
          raise SchemaError, 'a length-changing read transform requires an encoded section length'
        end
        with_encoded_cursor(reader, encoded_length) do |raw|
          chain = SectionChain.new(raw, budget, :read)
          with_transform(transform, chain, budget) do
            source_class = transform.seekable? ? SeekableSectionReadSource : SectionReadSource
            source = source_class.new(transform, chain, budget, decoded_length)
            decoded_reader = Reader.new(source, context)
            value = @type.read_checked(scope(owner), decoded_reader, context)
            DeferredIO.finish_region(decoded_reader)
            if !decoded_length.nil? && decoded_reader.offset != decoded_length
              raise DecodeError, 'section did not consume its decoded_length'
            end
            budget.step
            transform.after_read_transform
            if !transform.changes_stream_length? && chain.offset != decoded_reader.offset
              raise DecodeError, 'transform changed length without declaring it'
            end
            SectionValue.new(self, owner, value, true)
          end
        end
      end
    end

    def write(owner, value, writer, context, measurement = false)
      context.record do
        encoded_length = !measurement && @options.key?(:length) ? length(owner, :length, EncodeError) : nil
        decoded_length = @options.key?(:decoded_length) ? length(owner, :decoded_length, EncodeError) : nil
        budget = SectionBudget.new(context, :write, encoded_length)
        child_context = SectionWriteContext.new(context, budget)
        options = decoded_length.nil? ? {} : { :length => decoded_length }
        decoded_writer = Writer.new(child_context, options)
        value = value.bind(owner).__raw_value if value.is_a?(SectionValue)
        @type.write_checked(scope(owner), value, decoded_writer, child_context)
        DeferredIO.finish_region(decoded_writer)
        if !decoded_length.nil? && decoded_writer.offset != decoded_length
          raise EncodeError, 'section did not produce its decoded_length'
        end
        bytes = decoded_writer.bytes
        budget.prepare_write(bytes.bytesize)
        transform = transform_for(owner)
        with_encoded_cursor(writer, encoded_length) do |raw|
          chain = SectionChain.new(raw, budget, :write)
          with_transform(transform, chain, budget) do
            position = 0
            while position < bytes.bytesize
              count = bytes.bytesize - position
              count = 4096 if count > 4096
              budget.step
              transform.write(bytes.byteslice(position, count))
              position += count
            end
            budget.step
            transform.after_write_transform
            if !transform.changes_stream_length? && chain.offset != bytes.bytesize
              raise EncodeError, 'transform changed length without declaring it'
            end
          end
        end
      end
      nil
    end

    private

    def transform_for(owner)
      transform = owner.evaluate_parameter(@options[:transform])
      unless transform.is_a?(IO::Transform)
        raise SchemaError, 'transform factory must return a BinData::IO::Transform'
      end
      transform
    end

    def with_encoded_cursor(cursor, length)
      if length.nil?
        cursor.align_byte
        cursor.mark_position
        yield cursor
      else
        cursor.with_region(length) { |region| yield region }
      end
    end

    def with_transform(transform, chain, budget)
      begin
        budget.step
        transform.prepend_to_chain(chain)
        yield
      ensure
        transform.__detach_transform
      end
    end
  end

  class Section < Wrapper
    type_spec :section
    extend WrappedTypeDeclarations

    protected

    def do_num_bytes
      __wrapped_descriptor.encoded_num_bytes(self, raw_value, type_context.limits)
    end
  end

  register_descriptor(:section) { |options, defaults, depth| SectionType.new(options, defaults, depth) }
end
