# Direct output uses the same bounded cursors without retaining the whole file.
module BinData
  class StreamWriter < Writer
    class Sink
      attr_reader :extent, :position

      def initialize(stream)
        raise TypeError, 'output must provide blocking write(bytes)' unless stream.respond_to?(:write)
        @stream, @origin, @position, @extent = stream, 0, 0, 0
        @can_tell = false
        if stream.respond_to?(:pos)
          begin
            @origin = stream.pos
            @can_tell = true
          rescue StandardError
            @origin = 0
          end
        end
        unless @origin.is_a?(::Integer) && @origin >= 0
          raise EncodeError, 'stream position must be a nonnegative Integer'
        end
        @seekable = @can_tell && stream.respond_to?(:seek)
      end

      def seekable?; @seekable; end

      def check_position
        raise CursorError, 'output stream failed; create a new cursor' if @failed
        if @can_tell && @stream.pos != @origin + @position
          raise CursorError, 'the output stream position changed outside this cursor'
        end
      end

      def write_at(position, bytes)
        check_position
        raise CursorError, 'output cursor and stream positions differ' unless position == @position
        offset = 0
        while offset < bytes.bytesize
          begin
            count = @stream.write(bytes.byteslice(offset, bytes.bytesize - offset))
            unless count.is_a?(::Integer) && count > 0 && count <= bytes.bytesize - offset
              raise EncodeError, 'write must make progress and return its byte count'
            end
          rescue StandardError => error
            @failed = true
            raise error
          end
          offset += count
          @position += count
          @extent = @position if @position > @extent
          yield count
          if @can_tell && @stream.pos != @origin + @position
            @failed = true
            raise EncodeError, 'output position does not match the acknowledged byte count'
          end
        end
        offset
      end

      def seek(position)
        check_position
        raise CapabilityError, 'output stream is not seekable' unless @seekable
        begin
          @stream.seek(@origin + position, 0)
        rescue StandardError
          @seekable = false
          raise CapabilityError, 'underlying output stream rejected seek'
        end
        unless @stream.pos == @origin + position
          @failed = true
          raise EncodeError, 'seek did not reach the requested output offset'
        end
        @position = position
      end
    end

    def initialize(stream, context, options = {})
      raise TypeError, 'cursor requires a BinData::Context' unless context.is_a?(Context)
      length = validate_options(options)
      context.check_bytes(length) unless length.nil?
      context.check_output_extent(length) unless length.nil?
      @sink = Sink.new(stream)
      initialize_cursor(context, length)
      @pending_byte = nil
    end

    def bytes
      raise CapabilityError, 'direct output does not retain a binary String'
    end

    def extent
      available = @sink.extent - @start
      available = @offset if !@pending_byte.nil? && @offset > available
      available = 0 if available < 0
      !@length.nil? && available > @length ? @length : available
    end

    def seekable?; @sink.seekable?; end

    def align_byte
      ensure_access
      flush_pending_byte
      super
    end
    alias flushbits align_byte
    alias flush align_byte

    # close aborts a cursor. A partial staged byte has not reached the stream;
    # discard it and release the parent at the actual physical position.
    def close
      return self if @closed
      @child.close if @child
      unless @pending_byte.nil?
        @pending_byte = nil
        move_to(@offset - 1)
      end
      @bit_used = 0
      @bit_byte = 0
      @closed = true
      @parent.send(:release_child, self) if @parent
      self
    end

    protected

    def write_bytes(bytes)
      check_count(bytes.bytesize)
      @sink.write_at(@start + @offset, bytes) do |count|
        @context.consume_bytes(count)
        move_to(@offset + count)
      end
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
          check_count(1)
          @context.consume_bytes(1)
          move_to(@offset + 1)
        end
        @pending_byte = @bit_byte
        @bit_used = (@bit_used + take) % 8
        count -= take
        flush_pending_byte if @bit_used == 0
      end
    end

    def flush_pending_byte
      return if @pending_byte.nil?
      @sink.write_at(@start + @offset - 1, @pending_byte.chr.b) { |count| }
      @pending_byte = nil
    end

    def seek_to(position)
      flush_pending_byte
      @sink.seek(@start + position)
    end

    def make_child(length)
      check_child(length)
      align_byte
      mark_position
      child = self.class.allocate
      child.send(:initialize_cursor, @context, length, @start + @offset, self)
      child.instance_variable_set(:@sink, @sink)
      child.instance_variable_set(:@pending_byte, nil)
      @child = child
      child
    end
  end

  class << Writer
    alias __buffered_new new
    def new(*args)
      if self == Writer && !args[0].is_a?(Context)
        StreamWriter.new(*args)
      else
        __buffered_new(*args)
      end
    end
  end
end
