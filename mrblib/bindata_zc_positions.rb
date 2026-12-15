# A deferred pass retains a capability to one bounded region. Independent
# cursors share storage and budgets, and restore the sequential source position.
module BinData
  class CursorReference
    attr_reader :context, :start, :length, :identity, :mode

    def initialize(cursor)
      cursor.__send__(:ensure_access)
      @cursor, @context = cursor, cursor.context
      @start, @length = cursor.instance_variable_get(:@start), cursor.length
      @bounded = !@length.nil?
      @identity = cursor.__layout_identity
      @mode = cursor.is_a?(Reader) ? :read : :write
      if @mode == :read
        unless cursor.bounded? && cursor.seekable?
          raise CapabilityError, 'delayed reads require a bounded seekable reader'
        end
        @source = cursor.instance_variable_get(:@source)
      else
        raise CapabilityError, 'delayed writes require a seekable writer' unless cursor.seekable?
        @sink = cursor.instance_variable_get(:@sink)
        @buffer = cursor.instance_variable_get(:@buffer)
        @length ||= @context.output_extent_limit - @start
      end
    end

    def contains_cursor?(cursor)
      return false unless @identity.equal?(cursor.__layout_identity)
      origin = cursor.instance_variable_get(:@start)
      boundary = cursor.length
      @start >= origin && (boundary.nil? || @start + @length <= origin + boundary)
    end

    def check_target(position)
      @context.check_output_extent(position) if @mode == :write && !@bounded
      unless position.is_a?(::Integer) && position >= @start && position <= @start + @length
        raise(@mode == :read ? DecodeError : EncodeError, 'delayed offset is outside its captured region')
      end
    end

    def with_offset(position)
      check_target(position)
      @mode == :read ? read_at(position) { |view| yield view } : write_at(position) { |view| yield view }
    end

    private

    def prepare_view(klass, position)
      view = klass.allocate
      view.__send__(:initialize_cursor, @context, @bounded ? @length : nil, @start)
      view.instance_variable_set(:@layout_identity, @identity)
      view.__send__(:move_to, position - @start)
      view
    end

    def read_at(position)
      if @source.instance_variable_get(:@invalid_position)
        raise CursorError, 'input cursor restoration failed; create a new cursor'
      end
      raise CapabilityError, 'input source no longer supports seeking' unless @source.seekable?
      previous = @source.position
      @context.reserve_seeks(previous == position ? 1 : 2)
      view = prepare_view(Reader, position)
      view.instance_variable_set(:@source, @source)
      view.instance_variable_set(:@lookahead, [])
      failure = nil
      begin
        @source.seek(position) unless @source.position == position
        result = yield view
        [result, view.absolute_offset]
      rescue StandardError => error
        failure = error
        raise error
      ensure
        begin
          view.close
          @source.seek(previous) unless @source.position == previous
        rescue StandardError => error
          @source.instance_variable_set(:@invalid_position, true)
          raise error unless failure
        end
      end
    end

    def write_at(position)
      @cursor.align_byte unless @cursor.closed?
      previous = @sink ? @sink.position : @start + @cursor.offset
      extent = @sink ? @sink.extent : @buffer.bytesize
      initial = position > extent ? extent : position
      raise CursorError, 'captured output region has no initialized origin' if initial < @start
      @context.check_output_extent(position)
      gap = position - initial
      @context.check_bytes(gap)
      @context.reserve_seeks(previous == initial ? 1 : 2)
      view = prepare_view(@sink ? StreamWriter : Writer, initial)
      if @sink
        view.instance_variable_set(:@sink, @sink)
        view.instance_variable_set(:@pending_byte, nil)
      else
        view.instance_variable_set(:@buffer, @buffer)
      end
      failure = nil
      begin
        @sink.seek(initial) if @sink && @sink.position != initial
        while gap > 0
          count = gap > 4096 ? 4096 : gap
          view.write("\0".b * count)
          gap -= count
        end
        result = yield view
        view.align_byte
        [result, view.absolute_offset]
      rescue StandardError => error
        failure = error
        raise error
      ensure
        begin
          view.close
          @sink.seek(previous) if @sink && @sink.position != previous
        rescue StandardError => error
          raise error unless failure
        end
      end
    end
  end

  class ByteCursor
    def position_reference
      CursorReference.new(self)
    end
  end
end
