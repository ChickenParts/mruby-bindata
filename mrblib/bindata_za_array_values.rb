# Standalone arrays share record descriptors; byte arrays keep compact storage.
module BinData
  class Array < Scalar
    include ::Enumerable
    type_spec :array

    def [](*args); value[*args]; end
    def at(index)
      raise TypeError, 'array index must be an Integer' unless index.is_a?(::Integer)
      value[index]
    end
    def first(*args); value.first(*args); end
    def last(*args); value.last(*args); end
    def length; value.length; end
    alias size length
    def empty?; value.empty?; end
    def to_ary; value.dup; end
    alias to_a to_ary
    alias replace assign

    def each(&block)
      unless block
        return enum_for(:each) if respond_to?(:enum_for)
        raise ArgumentError, 'each requires a block in this mruby build'
      end
      value.each(&block)
      self
    end

    # With no search argument, index retains the containing element's index
    # used by lazy parameters. Use find_index for an Enumerable-style search.
    def index(*args, &block)
      return @index if args.empty? && !block
      find_index(*args, &block)
    end

    def find_index(*args, &block)
      raise ArgumentError, 'expected one value or a block' if args.length > 1 || (args.empty? && !block)
      value.each_with_index do |item, position|
        return position if args.empty? ? block.call(item) : Codec.values_equal?(item, args[0])
      end
      nil
    end

    def find_index_of(item)
      value.each_with_index { |element, position| return position if element.equal?(item) }
      nil
    end

    def []=(position, item)
      raise TypeError, 'array index must be an Integer' unless position.is_a?(::Integer)
      old_length = length
      position += old_length if position < 0
      raise IndexError, 'array index is before its beginning' if position < 0
      new_length = position >= old_length ? position + 1 : old_length
      mutate_array(new_length) do |items, context|
        append_defaults(items, position, context)
        scope = element_scope(position)
        items[position] = element_type.assign(items[position], item, scope)
      end
      item
    end

    def push(*items)
      concat(items)
    end

    def <<(item)
      push(item)
    end

    def concat(items)
      items = items.value if items.is_a?(Array)
      raise TypeError, 'concat requires an Array' unless items.is_a?(::Array)
      first_index = length
      mutate_array(first_index + items.length) do |result, context|
        items.each_with_index do |item, offset|
          result << element_type.normalize(item, element_scope(first_index + offset))
        end
      end
    end

    def unshift(*items)
      insert(0, *items)
    end

    def insert(position, *items)
      raise TypeError, 'array index must be an Integer' unless position.is_a?(::Integer)
      old_length = length
      position += old_length + 1 if position < 0
      raise IndexError, 'array index is before its beginning' if position < 0
      return self if items.empty?
      new_length = (position > old_length ? position : old_length) + items.length
      mutate_array(new_length) do |result, context|
        append_defaults(result, position, context)
        normalized = []
        items.each_with_index do |item, offset|
          normalized << element_type.normalize(item, element_scope(position + offset))
        end
        cursor = result.length - 1
        while cursor >= position
          result[cursor + normalized.length] = result[cursor]
          cursor -= 1
        end
        normalized.each_with_index { |item, offset| result[position + offset] = item }
      end
    end

    # Explicit growth is checked before allocating defaults. Indexed reads
    # never allocate or silently change the wire representation.
    def resize(count)
      unless count.is_a?(::Integer) && count >= 0
        raise ArgumentError, 'array size must be a nonnegative Integer'
      end
      mutate_array(count) do |items, context|
        items.pop while items.length > count
        append_defaults(items, count, context)
      end
    end

    def pop
      return nil if empty?
      result = nil
      mutate_array(length - 1) { |items, context| result = items.pop }
      result
    end

    def shift
      return nil if empty?
      result = nil
      mutate_array(length - 1) { |items, context| result = items.shift }
      result
    end

    def delete_at(position)
      raise TypeError, 'array index must be an Integer' unless position.is_a?(::Integer)
      position += length if position < 0
      return nil if position < 0 || position >= length
      result = nil
      mutate_array(length - 1) { |items, context| result = items.delete_at(position) }
      result
    end

    private

    def element_type
      descriptor = @descriptor
      descriptor = descriptor.type while descriptor.is_a?(ParameterizedType)
      descriptor.type
    end

    def append_defaults(items, count, context)
      while items.length < count
        items << element_type.default(element_scope(items.length), context)
      end
    end

    def mutate_array(count)
      raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
      context = default_copy_context
      context.check_array(count)
      items = value.dup
      with_scalar_context(context) do
        context.record do
          context.array(count)
          yield items, context
        end
      end
      # Rebind shifted children without normalizing their snapshots: a Choice
      # must retain its independently cached alternatives after insertion.
      @descriptor.normalize_cached(items, self, default_copy_context)
      @value = items
      @assigned = @materialized = true
      self
    end
  end

  # Array-like field values whose only retained payload is a binary String.
  # Snapshots deliberately return ordinary, detached Ruby Arrays.
  class ByteArrayValue
    include ::Enumerable
    attr_reader :overflow

    def initialize(bytes, overflow, owner)
      @bytes, @overflow, @owner = Codec.binary(bytes).dup.freeze, overflow, owner
    end

    def bind(owner)
      @owner = owner
      self
    end

    # The backing string is frozen; callers cannot bypass validation through it.
    def __bytes; @bytes; end
    def length; @bytes.bytesize; end
    alias size length
    def empty?; length == 0; end

    def [](*args)
      if args.length == 1 && args[0].is_a?(::Integer)
        index = args[0]
        index += length if index < 0
        return nil if index < 0 || index >= length
        return @bytes.getbyte(index)
      end
      unless (args.length == 1 && args[0].is_a?(::Range)) ||
             (args.length == 2 && args[0].is_a?(::Integer) && args[1].is_a?(::Integer))
        raise TypeError, 'expected an Integer index, Range, or start and length'
      end
      bytes = @bytes.byteslice(*args)
      bytes.nil? ? nil : snapshot_bytes(bytes, copy_context)
    end

    def at(index)
      raise TypeError, 'array index must be an Integer' unless index.is_a?(::Integer)
      self[index]
    end

    def first(*args)
      return self[0] if args.empty?
      raise ArgumentError, 'expected zero or one count' unless args.length == 1
      count = checked_count(args[0])
      self[0, count]
    end

    def last(*args)
      return self[-1] if args.empty?
      raise ArgumentError, 'expected zero or one count' unless args.length == 1
      count = checked_count(args[0])
      count = length if count > length
      self[length - count, count]
    end

    def each(&block)
      unless block
        return enum_for(:each) if respond_to?(:enum_for)
        raise ArgumentError, 'each requires a block in this mruby build'
      end
      @bytes.each_byte(&block)
      self
    end

    def index(*args, &block)
      raise ArgumentError, 'expected one value or a block' if args.length > 1 || (args.empty? && !block)
      position = 0
      each do |item|
        return position if args.empty? ? block.call(item) : Codec.values_equal?(item, args[0])
        position += 1
      end
      nil
    end
    alias find_index index

    def []=(position, item)
      raise TypeError, 'array index must be an Integer' unless position.is_a?(::Integer)
      position += length if position < 0
      raise IndexError, 'array index is before its beginning' if position < 0
      count = position >= length ? position + 1 : length
      copy_context.check_array(count)
      byte = normalized_byte(item)
      bytes = @bytes.dup
      bytes << ("\0".b * (count - length)) if count > length
      bytes.setbyte(position, byte)
      @bytes = bytes.freeze
      item
    end

    def push(*items); concat(items); end
    def <<(item); push(item); end

    def concat(items)
      incoming = converted_bytes(items, length)
      @bytes = (@bytes + incoming).freeze
      self
    end

    def unshift(*items); insert(0, *items); end

    def insert(position, *items)
      raise TypeError, 'array index must be an Integer' unless position.is_a?(::Integer)
      position += length + 1 if position < 0
      raise IndexError, 'array index is before its beginning' if position < 0
      return self if items.empty?
      base_length = position > length ? position : length
      incoming = converted_bytes(items, base_length)
      before = @bytes.byteslice(0, position) || ''.b
      before += "\0".b * (position - length) if position > length
      after = position < length ? @bytes.byteslice(position, length - position) : ''.b
      @bytes = (before + incoming + after).freeze
      self
    end

    def resize(count)
      count = checked_count(count)
      copy_context.check_array(count)
      @bytes = if count > length
        (@bytes + "\0".b * (count - length)).freeze
      else
        @bytes.byteslice(0, count).freeze
      end
      self
    end

    def clear
      @bytes = ''.b.freeze
      self
    end

    def replace(items)
      @bytes = converted_bytes(items, 0).freeze
      self
    end
    alias assign replace

    def pop
      return nil if empty?
      result = self[-1]
      @bytes = @bytes.byteslice(0, length - 1).freeze
      result
    end

    def shift
      return nil if empty?
      result = self[0]
      @bytes = @bytes.byteslice(1, length - 1).freeze
      result
    end

    def delete_at(position)
      raise TypeError, 'array index must be an Integer' unless position.is_a?(::Integer)
      position += length if position < 0
      return nil if position < 0 || position >= length
      result = self[position]
      @bytes = (@bytes.byteslice(0, position) + @bytes.byteslice(position + 1, length - position - 1)).freeze
      result
    end

    def snapshot; snapshot_with_context(copy_context); end
    alias to_ary snapshot
    alias to_a snapshot
    def snapshot_with_context(context); snapshot_bytes(@bytes, context); end

    def copy_with_context(context)
      context.record do
        context.array(length)
        ByteArrayValue.new(@bytes, @overflow, @owner)
      end
    end

    def to_binary_s; @bytes.dup; end
    alias to_s to_binary_s
    def inspect; "#<BinData::ByteArrayValue: #{snapshot.inspect}>"; end

    def ==(other)
      other = other.value if other.is_a?(Scalar)
      return @bytes == other.__bytes if other.is_a?(ByteArrayValue)
      return false unless other.is_a?(::Array) && length == other.length
      copy_context.check_array(length)
      length.times do |position|
        return false unless Codec.values_equal?(@bytes.getbyte(position), other[position])
      end
      true
    end

    private

    def copy_context
      @owner ? @owner.default_copy_context : Context.new({})
    end

    def checked_count(count)
      unless count.is_a?(::Integer) && count >= 0
        raise ArgumentError, 'array size must be a nonnegative Integer'
      end
      count
    end

    def normalized_byte(item)
      item = item.snapshot if item.is_a?(Scalar)
      Codec.normalize_integer(item, 8, false, @overflow)
    end

    def converted_bytes(items, existing)
      items = items.value if items.is_a?(Scalar)
      items = items.__bytes if items.is_a?(ByteArrayValue)
      if items.is_a?(::String)
        copy_context.check_array(existing + items.bytesize)
        return Codec.binary(items).dup
      end
      raise TypeError, 'byte array requires an Array or binary String' unless items.is_a?(::Array)
      copy_context.check_array(existing + items.length)
      bytes = ''.b
      items.each { |item| bytes << normalized_byte(item).chr.b }
      bytes
    end

    def snapshot_bytes(bytes, context)
      context.record do
        context.array(bytes.bytesize)
        result = []
        bytes.each_byte { |byte| result << byte }
        result
      end
    end
  end

  class Uint8ArrayType < Type
    attr_reader :overflow

    def initialize(options, defaults)
      super(:uint8_array, options, [:initial_length, :read_until, :strict_length, :overflow])
      if @options.key?(:initial_length) && @options.key?(:read_until)
        raise SchemaError, 'uint8_array initial_length and read_until are mutually exclusive'
      end
      if @options.key?(:read_until) && @options[:read_until] != :eof
        raise SchemaError, 'uint8_array read_until must be :eof'
      end
      if @options.key?(:strict_length)
        unless @options[:strict_length] == true || @options[:strict_length] == false
          raise SchemaError, 'uint8_array strict_length must be true or false'
        end
        raise SchemaError, 'uint8_array strict_length requires initial_length' unless fixed_length?
      end
      @overflow = @options.key?(:overflow) ? @options[:overflow] : (defaults.key?(:overflow) ? defaults[:overflow] : :raise)
      begin
        Codec.validate_overflow(@overflow)
      rescue ArgumentError, TypeError => error
        raise SchemaError, error.message
      end
      finish
    end

    def fixed_length?; @options.key?(:initial_length); end
    def eof?; @options[:read_until] == :eof; end
    def strict_length?; @options.key?(:strict_length) ? @options[:strict_length] : true; end
    def declared_length(owner, error_class = DecodeError)
      fixed_length? ? length(owner, :initial_length, error_class) : 0
    end

    def default_value(owner, context = nil)
      context ||= owner.default_copy_context
      context.record do
        count = declared_length(owner)
        context.array(count)
        ByteArrayValue.new("\0".b * count, @overflow, owner)
      end
    end

    def normalize(value, owner)
      value = value.value if value.is_a?(Scalar)
      value = value.__bytes if value.is_a?(ByteArrayValue)
      if value.is_a?(::String)
        owner.active_type_context.check_array(value.bytesize) if owner.active_type_context
        return ByteArrayValue.new(value, @overflow, owner)
      end
      raise TypeError, 'byte array requires an Array or binary String' unless value.is_a?(::Array)
      owner.active_type_context.check_array(value.length) if owner.active_type_context
      bytes = ''.b
      value.each do |item|
        item = item.snapshot if item.is_a?(Scalar)
        bytes << Codec.normalize_integer(item, 8, false, @overflow).chr.b
      end
      ByteArrayValue.new(bytes, @overflow, owner)
    end

    def normalize_cached(value, owner, context = nil)
      result = value.is_a?(ByteArrayValue) && value.overflow == @overflow ? value.bind(owner) : normalize(value, owner)
      if context
        context.record { context.array(result.length) }
      elsif owner.active_type_context
        owner.active_type_context.check_array(result.length)
      end
      result
    end

    def read(owner, reader, context)
      # A byte array always starts at the next whole byte, including when it
      # is empty. Remaining bits in a preceding packed header are padding.
      reader.align_byte
      reader.mark_position
      context.record do
        bytes = ''.b
        if eof? && !reader.bounded?
          until reader.at_end?
            raise LimitError, 'array length limit exceeded' if bytes.bytesize >= context.limits[:max_array_length]
            context.array(1)
            bytes << reader.read(1)
          end
        else
          count = eof? ? reader.remaining : declared_length(owner)
          context.array(count)
          bytes = reader.read(count)
        end
        ByteArrayValue.new(bytes, @overflow, owner)
      end
    end

    def write(owner, value, writer, context)
      value = normalize_cached(value, owner)
      writer.align_byte
      writer.mark_position
      context.record do
        if fixed_length? && strict_length? && !Codec.values_equal?(value.length, declared_length(owner, EncodeError))
          raise EncodeError, 'byte array count mismatch'
        end
        context.array(value.length)
        writer.write(value.__bytes)
      end
    end
  end

  register_descriptor(:uint8_array) do |options, defaults, depth|
    Uint8ArrayType.new(options, defaults)
  end

  class Uint8Array < Scalar
    include ::Enumerable
    type_spec :uint8_array

    def [](*args); value[*args]; end
    def at(index); value.at(index); end
    def first(*args); value.first(*args); end
    def last(*args); value.last(*args); end
    def length; value.length; end
    alias size length
    def empty?; value.empty?; end
    def to_ary; snapshot; end
    alias to_a to_ary
    alias replace assign
    def each(&block)
      return value.each unless block
      value.each(&block)
      self
    end
    def index(*args, &block)
      return @index if args.empty? && !block
      value.index(*args, &block)
    end
    def find_index(*args, &block); value.find_index(*args, &block); end

    def []=(position, item)
      mutate_bytes(:[]=, position, item)
      item
    end
    def push(*items); mutate_bytes(:push, *items); self; end
    def <<(item); push(item); end
    def unshift(*items); mutate_bytes(:unshift, *items); self; end
    def concat(items); mutate_bytes(:concat, items); self; end
    def insert(position, *items); mutate_bytes(:insert, position, *items); self; end
    def resize(count); mutate_bytes(:resize, count); self; end
    def pop; mutate_bytes(:pop); end
    def shift; mutate_bytes(:shift); end
    def delete_at(position); mutate_bytes(:delete_at, position); end

    private

    def mutate_bytes(method, *args)
      raise ArgumentError, 'computed values are read-only' if @descriptor.computed?
      result = value.__send__(method, *args)
      @assigned = @materialized = true
      result
    end
  end
end
