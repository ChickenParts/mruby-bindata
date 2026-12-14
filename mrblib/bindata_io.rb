# Shared budgets and byte cursors for records and standalone values.
module BinData
  class CapabilityError < Error; end
  class CursorError < Error; end

  # One budget follows the whole operation, including every nested region.
  # bytes counts actual reads/writes, including rereads and overwrites.
  class Context
    attr_reader :limits, :bytes, :seeks

    def initialize(options)
      raise ArgumentError, 'limits must be a Hash' unless options.is_a?(::Hash)
      @limits = DEFAULT_LIMITS.merge(options)
      @limits.each do |name, value|
        unless DEFAULT_LIMITS.key?(name) && value.is_a?(::Integer) && value >= 0
          raise ArgumentError, "invalid limit #{name}"
        end
      end
      @limits.freeze
      @bytes = 0
      @seeks = 0
      @depth = 0
      @elements = 0
    end

    def check_bytes(count)
      unless count.is_a?(::Integer) && count >= 0
        raise DecodeError, 'byte length must be a nonnegative Integer'
      end
      if count > @limits[:max_bytes] - @bytes
        raise LimitError, 'max_bytes exceeded'
      end
    end

    def consume_bytes(count)
      check_bytes(count)
      @bytes += count
    end

    def seek
      maximum = @limits.key?(:max_seeks) ? @limits[:max_seeks] : 65_536
      raise LimitError, 'max_seeks exceeded' if @seeks >= maximum
      @seeks += 1
    end

    def check_array(count)
      unless count.is_a?(::Integer) && count >= 0
        raise DecodeError, 'array length must be a nonnegative Integer'
      end
      if count > @limits[:max_array_length] || count > @limits[:max_total_elements] - @elements
        raise LimitError, 'array element budget exceeded'
      end
    end

    def array(count)
      check_array(count)
      @elements += count
    end

    def remaining_elements
      @limits[:max_total_elements] - @elements
    end

    def remaining_depth
      @limits[:max_depth] - @depth
    end

    def record
      raise LimitError, 'max_depth exceeded' if @depth >= @limits[:max_depth]
      @depth += 1
      begin
        yield
      ensure
        @depth -= 1
      end
    end
  end

  # Shared region lifetime rules. A child has exclusive use of its parent until
  # finish/close, and its position is always relative to the child's own start.
  class ByteCursor
    attr_reader :offset, :length, :context

    def remaining
      ensure_access
      raise CapabilityError, 'cursor size is unknown; supply an explicit length' if @length.nil?
      @length - @offset
    end

    def bounded?
      !@length.nil?
    end

    def closed?
      @closed
    end

    def seek(position, whence = :start)
      ensure_access
      raise ArgumentError, 'seek position must be an Integer' unless position.is_a?(::Integer)
      raise CapabilityError, 'cursor does not support bounded seeking' unless seekable?
      base = case whence
      when :start, 0 then 0
      when :current, 1 then @offset
      when :end, 2 then seek_end
      else raise ArgumentError, 'seek origin must be :start, :current, or :end'
      end
      target = base + position
      if target < 0 || target > seek_end
        raise cursor_error, 'seek is outside the cursor bounds'
      end
      return @offset if target == @offset
      @context.seek
      seek_to(target)
      move_to(target)
      @offset
    end

    # With exact:false readers consume the remainder and writers pad it with
    # zero bytes. A failed direct finish leaves the child available for retry.
    def finish(options = {})
      ensure_access
      validate_finish_options(options)
      raise CapabilityError, 'cannot finish a region of unknown size' if @length.nil?
      exact = options.key?(:exact) ? options[:exact] : true
      if exact && @offset != @length
        raise cursor_error, "region has #{@length - @offset} unconsumed bytes"
      end
      finish_remaining unless exact
      close
      @parent || self
    end

    # Abort a region at its current position without reading, padding or seeking.
    # This releases the cursor, not the caller-owned file or stream.
    def close
      return self if @closed
      @child.close if @child
      @closed = true
      @parent.send(:release_child, self) if @parent
      self
    end

    def with_region(length, options = {})
      validate_finish_options(options)
      child = make_child(length)
      begin
        result = yield child
        child.finish(options)
        result
      ensure
        child.close
      end
    end

    protected

    def initialize_cursor(context, length, start = 0, parent = nil)
      raise TypeError, 'cursor requires a BinData::Context' unless context.is_a?(Context)
      @context, @length, @start, @parent = context, length, start, parent
      @region_depth = parent ? parent.instance_variable_get(:@region_depth) + 1 : 0
      @offset = 0
      @child = nil
      @closed = false
    end

    def ensure_access
      raise CursorError, 'cursor is closed' if @closed
      raise CursorError, 'finish or close the active child region first' if @child
    end

    def validate_options(options)
      raise ArgumentError, 'cursor options must be a Hash' unless options.is_a?(::Hash)
      options.each_key { |key| raise ArgumentError, "unsupported cursor option #{key}" unless key == :length }
      return nil unless options.key?(:length)
      length = options[:length]
      unless length.is_a?(::Integer) && length >= 0
        raise ArgumentError, 'cursor length must be a nonnegative Integer'
      end
      length
    end

    def validate_finish_options(options)
      raise ArgumentError, 'region options must be a Hash' unless options.is_a?(::Hash)
      options.each do |key, value|
        unless key == :exact && (value == true || value == false)
          raise ArgumentError, 'region accepts only exact: true or false'
        end
      end
    end

    def check_count(count)
      @context.check_bytes(count)
      if !@length.nil? && count > @length - @offset
        raise cursor_error, "need #{count} bytes with #{@length - @offset} remaining in region"
      end
    end

    def check_child(length)
      ensure_access
      check_count(length)
      if @region_depth >= @context.limits[:max_depth]
        raise LimitError, 'max_depth exceeded for cursor regions'
      end
    end

    def move_to(position)
      @offset = position
      @parent.send(:move_to, @start - @parent.instance_variable_get(:@start) + position) if @parent
    end

    def release_child(child)
      @child = nil if @child.equal?(child)
    end
  end

  class Reader < ByteCursor
    # One source is shared by all live regions. Its position is relative to the
    # stream's position at construction, never to a file-global offset.
    class Source
      attr_reader :length, :position

      def initialize(source)
        unless source.is_a?(::String) || source.respond_to?(:read)
          raise TypeError, 'read expects a String or a blocking read(n) object'
        end
        @source = source
        @position = 0
        @observed_eof = nil
        @string = source.is_a?(::String)
        @origin = 0
        @can_tell = false
        @seekable = @string
        if @string
          @length = source.bytesize
        else
          if source.respond_to?(:pos)
            begin
              @origin = source.pos
              @can_tell = true
            rescue StandardError
              # Pipes and sockets can expose IO#pos while rejecting it.
              @origin = 0
            end
          end
          if @can_tell
            unless @origin.is_a?(::Integer) && @origin >= 0
              raise DecodeError, 'stream position must be a nonnegative Integer'
            end
            @seekable = source.respond_to?(:seek)
            begin
              size = if source.respond_to?(:size)
                source.size
              elsif source.respond_to?(:stat)
                source.stat.size
              end
            rescue StandardError
              # A position alone does not imply an available extent.
              size = nil
            end
            unless size.nil? || (size.is_a?(::Integer) && size >= @origin)
              raise DecodeError, 'stream size must be an Integer at least as large as its position'
            end
            @length = size.nil? ? nil : size - @origin
          end
        end
      end

      def seekable?
        @seekable
      end

      def observed_eof?
        @observed_eof == @position
      end

      def read(count)
        if @string
          if count > @source.bytesize - @position
            @observed_eof = @position
            raise TruncatedError, "unexpected EOF at offset #{@position}"
          end
          result = @source.byteslice(@position, count).b
        else
          check_position
          result = @source.read(count)
          if result.nil? || result == ''
            @observed_eof = @position
            raise TruncatedError, "unexpected EOF at offset #{@position}"
          end
          unless result.is_a?(::String) && result.bytesize <= count
            raise DecodeError, 'read(n) must return at most n bytes'
          end
          result = result.b
        end
        @position += result.bytesize
        result
      end

      def seek(position)
        unless @string
          check_position
          begin
            @source.seek(@origin + position, 0)
          rescue StandardError
            @seekable = false
            raise CapabilityError, 'underlying stream rejected seek'
          end
          unless @source.pos == @origin + position
            raise DecodeError, 'seek did not reach the requested byte offset'
          end
        end
        @position = position
      end

      private

      def check_position
        if @can_tell && @source.pos != @origin + @position
          raise CursorError, 'the underlying stream position changed outside this cursor'
        end
      end
    end

    def initialize(source, context, options = {})
      raise TypeError, 'cursor requires a BinData::Context' unless context.is_a?(Context)
      explicit_length = validate_options(options)
      context.check_bytes(explicit_length) unless explicit_length.nil?
      @source = Source.new(source)
      if !explicit_length.nil? && !@source.length.nil? && explicit_length > @source.length
        raise TruncatedError, 'declared region extends beyond the source'
      end
      initialize_cursor(context, explicit_length.nil? ? @source.length : explicit_length)
    end

    def read(count)
      ensure_access
      check_count(count)
      result = ''.b
      while result.bytesize < count
        chunk = @source.read(count - result.bytesize)
        @context.consume_bytes(chunk.bytesize)
        move_to(@offset + chunk.bytesize)
        result << chunk
      end
      result
    end

    def read_remaining
      read(remaining)
    end

    def eof?
      ensure_access
      return remaining == 0 unless @length.nil?
      return true if @source.observed_eof?
      raise CapabilityError, 'EOF is unknown on this unbounded stream'
    end

    def seekable?
      @source.seekable? && !@length.nil?
    end

    # Skip by reading a bounded chunk at a time, including on seekable sources.
    # Padding must actually exist, and skipped bytes count toward the budget.
    def skip(count)
      ensure_access
      check_count(count)
      left = count
      while left > 0
        chunk = left > 4096 ? 4096 : left
        read(chunk)
        left -= chunk
      end
      self
    end

    def subreader(length)
      make_child(length)
    end

    protected

    def cursor_error
      TruncatedError
    end

    def seek_end
      @length
    end

    def seek_to(position)
      @source.seek(@start + position)
    end

    def finish_remaining
      skip(remaining)
    end

    def make_child(length)
      check_child(length)
      child = self.class.allocate
      child.send(:initialize_cursor, @context, length, @start + @offset, self)
      child.instance_variable_set(:@source, @source)
      @child = child
      child
    end
  end

  # Output remains buffered: Record#write supplies blocking partial-write loops.
  # Overwrites are allowed only within initialized bytes; sparse output is not.
  class Writer < ByteCursor
    def initialize(context, options = {})
      raise TypeError, 'cursor requires a BinData::Context' unless context.is_a?(Context)
      length = validate_options(options)
      context.check_bytes(length) unless length.nil?
      @buffer = ''.b
      initialize_cursor(context, length)
    end

    def bytes
      ensure_access
      @buffer.byteslice(@start, extent).b
    end

    def extent
      available = @buffer.bytesize - @start
      available = 0 if available < 0
      !@length.nil? && available > @length ? @length : available
    end

    def write(bytes)
      ensure_access
      raise TypeError, 'write expects a String of bytes' unless bytes.is_a?(::String)
      check_count(bytes.bytesize)
      @context.consume_bytes(bytes.bytesize)
      at = @start + @offset
      if at == @buffer.bytesize
        @buffer << bytes.b
      else
        @buffer[at, bytes.bytesize] = bytes.b
      end
      move_to(@offset + bytes.bytesize)
      bytes.bytesize
    end

    def seekable?
      true
    end

    def subwriter(length)
      make_child(length)
    end

    protected

    def cursor_error
      EncodeError
    end

    def seek_end
      extent
    end

    def seek_to(position)
      # Shared byte storage needs no physical stream seek.
    end

    def finish_remaining
      left = remaining
      @context.check_bytes(left)
      while left > 0
        count = left > 4096 ? 4096 : left
        write("\0".b * count)
        left -= count
      end
    end

    def make_child(length)
      check_child(length)
      child = self.class.allocate
      child.send(:initialize_cursor, @context, length, @start + @offset, self)
      child.instance_variable_set(:@buffer, @buffer)
      @child = child
      child
    end
  end
end
