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
      @transform_counts = { :encoded => 0, :decoded => 0, :work => 0 }
      @deferred_tasks = 0
      @scan_bytes = 0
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

    # Deferred passes reserve their outbound and restoration seeks together,
    # so exhausting the work budget cannot strand the sequential cursor.
    def reserve_seeks(count)
      unless count.is_a?(::Integer) && count >= 0
        raise ArgumentError, 'seek reservation must be a nonnegative Integer'
      end
      raise LimitError, 'max_seeks exceeded' if count > @limits[:max_seeks] - @seeks
      @seeks += count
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

    def check_transform(kind, count)
      unless @transform_counts.key?(kind) && count.is_a?(::Integer) && count >= 0
        raise ArgumentError, 'invalid transform counter or count'
      end
      key = kind == :work ? :max_transform_work : (kind == :encoded ? :max_transform_encoded_bytes : :max_transform_decoded_bytes)
      raise LimitError, "#{key} exceeded" if count > @limits[key] - @transform_counts[kind]
    end

    def consume_transform(kind, count)
      check_transform(kind, count)
      @transform_counts[kind] += count
    end

    def transform_count(kind)
      raise ArgumentError, 'invalid transform counter' unless @transform_counts.key?(kind)
      @transform_counts[kind]
    end

    def deferred_task
      raise LimitError, 'max_deferred_tasks exceeded' if @deferred_tasks >= @limits[:max_deferred_tasks]
      @deferred_tasks += 1
    end

    def with_deferred_depth(captured)
      unless captured.is_a?(::Integer) && captured >= 0
        raise ArgumentError, 'captured depth must be a nonnegative Integer'
      end
      @deferred_nesting ||= 0
      if captured > @limits[:max_depth] || @deferred_nesting >= @limits[:max_depth]
        raise LimitError, 'max_depth exceeded during delayed I/O'
      end
      previous = @depth
      @depth = captured if captured > @depth
      @deferred_nesting += 1
      begin
        yield
      ensure
        @depth = previous
        @deferred_nesting -= 1
      end
    end

    def scan_byte
      raise LimitError, 'max_scan_bytes exceeded' if @scan_bytes >= @limits[:max_scan_bytes]
      @scan_bytes += 1
    end

    def check_output_extent(extent)
      unless extent.is_a?(::Integer) && extent >= 0
        raise EncodeError, 'output extent must be a nonnegative Integer'
      end
      raise LimitError, 'max_output_extent exceeded' if extent > output_extent_limit
    end

    def output_extent_limit; @limits[:max_output_extent]; end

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

    # Region cursors share one traversal identity; independent measurements do
    # not publish positions into an active traversal of their containing record.
    def __layout_identity; @layout_identity; end

    # Absolute positions are relative to the root cursor's initial origin, not
    # to the physical file's preexisting seek position.
    def absolute_offset
      ensure_access
      @start + @offset
    end

    def bit_position
      absolute_offset * 8 - (@bit_used > 0 ? 8 - @bit_used : 0)
    end

    # The schema layer observes first I/O after implicit byte/order alignment.
    # Nested regions share observers so their first access is visible too.
    def mark_position
      position = bit_position
      @position_markers.each { |marker| marker[0] = position if marker[0].nil? }
      position
    end

    def capture_position
      marker = [nil]
      fallback = bit_position
      @position_markers << marker
      begin
        result = yield
        [result, marker[0].nil? ? fallback : marker[0]]
      ensure
        @position_markers.pop
      end
    end

    # Byte offsets count bytes already touched. A partial byte is therefore
    # included in offset; bit_offset identifies the bits used within that byte.
    def bit_offset
      ensure_access
      @bit_used
    end

    # Readers discard unread bits; writers have already stored zeroes in the
    # unused positions. Alignment never seeks or charges the same byte twice.
    def align_byte
      ensure_access
      @bit_used = 0
      @bit_byte = 0
      self
    end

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
      if target == @offset
        align_byte
        return @offset
      end
      @context.seek
      seek_to(target)
      align_byte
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
      align_byte
      finish_remaining unless exact
      close
      @parent || self
    end

    # Abort a region at its current position without reading, padding or seeking.
    # This releases the cursor, not the caller-owned file or stream.
    def close
      return self if @closed
      @child.close if @child
      align_byte
      @closed = true
      @parent.send(:release_child, self) if @parent
      self
    end

    def with_region(length, options = {})
      validate_finish_options(options)
      child = make_child(length)
      begin
        result = yield child
        DeferredIO.finish_region(child)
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
      @bit_used = 0
      @bit_byte = 0
      @bit_order = nil
      @child = nil
      @closed = false
      @position_markers = parent ? parent.instance_variable_get(:@position_markers) : []
      @layout_identity = parent ? parent.__layout_identity : Object.new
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

    def check_bits(nbits, order)
      BitCodec.validate_width(nbits)
      BitCodec.validate_order(order)
      available = @bit_order == order && @bit_used > 0 ? 8 - @bit_used : 0
      extra = nbits - available
      check_count(extra > 0 ? (extra + 7) / 8 : 0)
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
        raise CursorError, 'input cursor restoration failed; create a new cursor' if @invalid_position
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
        raise CursorError, 'input cursor restoration failed; create a new cursor' if @invalid_position
        unless @string
          check_position
          begin
            @source.seek(@origin + position, 0)
          rescue BinData::Error => error
            raise error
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
      @lookahead = []
      if !explicit_length.nil? && !@source.length.nil? && explicit_length > @source.length
        raise TruncatedError, 'declared region extends beyond the source'
      end
      initialize_cursor(context, explicit_length.nil? ? @source.length : explicit_length)
    end

    def read(count)
      ensure_access
      check_count(count)
      align_byte
      mark_position
      read_bytes(count)
    end

    # Big order consumes each byte from its most significant bit. Little
    # order consumes its least significant bit first and makes the first bit
    # read the least significant bit of the returned integer.
    def read_bits(nbits, order = :big)
      ensure_access
      check_bits(nbits, order)
      align_byte if @bit_order != order
      @bit_order = order
      mark_position
      result = 0
      consumed = 0
      while consumed < nbits
        @bit_byte = read_bytes(1).getbyte(0) if @bit_used == 0
        count = nbits - consumed
        available = 8 - @bit_used
        count = available if count > available
        shift = order == :big ? 8 - @bit_used - count : @bit_used
        piece = (@bit_byte >> shift) & ((1 << count) - 1)
        if order == :big
          result = (result << count) + piece
        else
          result += piece << consumed
        end
        consumed += count
        @bit_used = (@bit_used + count) % 8
      end
      result
    end

    alias readbits read_bits
    alias reset_read_bits align_byte

    def read_remaining
      read(remaining)
    end

    protected

    def read_bytes(count)
      check_count(count)
      result = ''.b
      while result.bytesize < count
        if @lookahead.empty?
          chunk = @source.read(count - result.bytesize)
          @context.consume_bytes(chunk.bytesize)
        else
          # A lookahead byte was charged when physically fetched. Consuming
          # its buffered copy advances position without charging it again.
          chunk = @lookahead.shift
        end
        move_to(@offset + chunk.bytesize)
        result << chunk
      end
      result
    end

    public

    def eof?
      ensure_access
      return remaining == 0 unless @length.nil?
      return false unless @lookahead.empty?
      return true if @source.observed_eof?
      raise CapabilityError, 'EOF is unknown on this unbounded stream'
    end

    # Unlike byte-oriented eof?, this accounts for buffered packed bits and can
    # probe an unknown-size stream. A probe reserves budget for at most one byte;
    # an empty EOF result consumes none. Exact-budget unknown streams therefore
    # need a known bound or one byte of probing headroom.
    def at_end?
      ensure_access
      return false if @bit_used > 0
      return remaining == 0 unless @length.nil?
      return false unless @lookahead.empty?
      return true if @source.observed_eof?
      @context.check_bytes(1)
      begin
        byte = @source.read(1)
      rescue TruncatedError => error
        raise error unless @source.observed_eof?
        return true
      end
      @context.consume_bytes(byte.bytesize)
      @lookahead << byte
      false
    end

    def seekable?
      @source.seekable? && !@length.nil?
    end

    # Skip by reading a bounded chunk at a time, including on seekable sources.
    # Padding must actually exist, and skipped bytes count toward the budget.
    def skip(count)
      ensure_access
      check_count(count)
      align_byte
      mark_position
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

    def check_count(count)
      unless count.is_a?(::Integer) && count >= 0
        raise DecodeError, 'byte length must be a nonnegative Integer'
      end
      cached = @lookahead && !@lookahead.empty? ? 1 : 0
      @context.check_bytes(count > cached ? count - cached : 0)
      if !@length.nil? && count > @length - @offset
        raise cursor_error, "need #{count} bytes with #{@length - @offset} remaining in region"
      end
    end

    def seek_end
      @length
    end

    def seek_to(position)
      @source.seek(@start + position)
      @lookahead.clear
    end

    def finish_remaining
      skip(remaining)
    end

    def make_child(length)
      check_child(length)
      align_byte
      mark_position
      child = self.class.allocate
      child.send(:initialize_cursor, @context, length, @start + @offset, self)
      child.instance_variable_set(:@source, @source)
      child.instance_variable_set(:@lookahead, @lookahead)
      @child = child
      child
    end
  end

  # Buffered output supports bounded backpatching. StreamWriter uses the same
  # cursor contract with a caller-owned sink and one pending packed byte.
  class Writer < ByteCursor
    def initialize(context, options = {})
      raise TypeError, 'cursor requires a BinData::Context' unless context.is_a?(Context)
      length = validate_options(options)
      context.check_bytes(length) unless length.nil?
      context.check_output_extent(length) unless length.nil?
      @buffer = ''.b
      initialize_cursor(context, length)
    end

    def bytes
      ensure_access
      align_byte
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
      align_byte
      mark_position
      write_bytes(bytes)
    end

    # A newly touched byte is reserved, zero padded and charged immediately.
    # Later bits in that same byte only fill the reservation, including when
    # the byte budget or enclosing region has no whole bytes remaining.
    def write_bits(value, nbits, order = :big)
      ensure_access
      check_bits(nbits, order)
      value = BitCodec.normalize(value, nbits, false, :raise)
      digits = ''.b
      ((nbits + 7) / 8).times do
        digits << (value & 255).chr.b
        value >>= 8 if value > 0
      end
      align_byte if @bit_order != order
      @bit_order = order
      mark_position
      if order == :big
        index = digits.bytesize - 1
        count = nbits % 8
        count = 8 if count == 0
        while index >= 0
          append_bits(digits.getbyte(index), count, order)
          count = 8
          index -= 1
        end
      else
        index = 0
        left = nbits
        while left > 0
          count = left > 8 ? 8 : left
          append_bits(digits.getbyte(index), count, order)
          left -= count
          index += 1
        end
      end
      nbits
    end

    alias writebits write_bits
    alias flushbits align_byte
    alias flush align_byte

    protected

    def check_count(count)
      super
      @context.check_output_extent(@start + @offset + count)
    end

    def write_bytes(bytes)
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

    def append_bits(value, count, order)
      while count > 0
        fresh = @bit_used == 0
        @bit_byte = 0 if fresh
        take = 8 - @bit_used
        take = count if take > count
        if order == :big
          piece = (value >> (count - take)) & ((1 << take) - 1)
          @bit_byte += piece << (8 - @bit_used - take)
        else
          piece = value & ((1 << take) - 1)
          @bit_byte += piece << @bit_used
          value >>= take
        end
        if fresh
          write_bytes(@bit_byte.chr.b)
        else
          @buffer[@start + @offset - 1, 1] = @bit_byte.chr.b
        end
        @bit_used = (@bit_used + take) % 8
        count -= take
      end
    end

    public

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
      align_byte
      mark_position
      child = self.class.allocate
      child.send(:initialize_cursor, @context, length, @start + @offset, self)
      child.instance_variable_set(:@buffer, @buffer)
      @child = child
      child
    end
  end
end
