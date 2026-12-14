# Physical lookahead, logical positions, and packed-bit EOF are distinct.
module BinDataBoundaryTests
  class Stream
    attr_reader :calls, :offset
    def initialize(bytes)
      @bytes, @offset, @calls = bytes, 0, []
    end
    def read(count)
      @calls << count
      return nil if @offset == @bytes.bytesize
      value = @bytes.byteslice(@offset, count)
      @offset += value.bytesize
      value
    end
  end

  class SeekStream < Stream
    def pos; @offset; end
    def seek(position, whence)
      raise ArgumentError, 'expected absolute seek' unless whence == 0
      @offset = position
    end
  end

  class BrokenStream
    def initialize(value); @value = value; end
    def read(count)
      raise @value.class, @value.message if @value.is_a?(Exception)
      @value
    end
  end
end

assert('bit-aware EOF retains remaining packed input while byte EOF is exhausted') do
  context = BinData::Context.new(:max_bytes => 1)
  reader = BinData::Reader.new("\xb3".b, context)
  assert_equal 5, reader.read_bits(3)
  assert_equal 1, reader.offset
  assert_equal 1, reader.absolute_offset
  assert_equal 3, reader.bit_position
  assert_true reader.eof?
  assert_false reader.at_end?
  assert_equal 19, reader.read_bits(5)
  assert_equal 8, reader.bit_position
  assert_true reader.at_end?
  assert_equal 1, context.bytes
end

assert('EOF lookahead is charged once and does not move the logical cursor') do
  stream = BinDataBoundaryTests::Stream.new('ab')
  context = BinData::Context.new(:max_bytes => 3)
  reader = BinData::Reader.new(stream, context)
  assert_false reader.at_end?
  assert_false reader.at_end?
  assert_false reader.eof?
  assert_equal [1], stream.calls
  assert_equal 1, stream.offset
  assert_equal 0, reader.offset
  assert_equal 0, reader.bit_position
  assert_equal 1, context.bytes
  assert_equal 'a'.b, reader.read(1)
  assert_equal 1, context.bytes
  assert_false reader.at_end?
  child = reader.subreader(1)
  assert_equal 1, child.absolute_offset
  assert_equal 'b'.b, child.read(1)
  assert_true child.at_end?
  child.finish
  assert_equal 2, reader.offset
  assert_true reader.at_end?
  assert_true reader.at_end?
  assert_true reader.eof?
  assert_equal [1, 1, 1], stream.calls
  assert_equal 2, context.bytes
end

assert('unknown EOF probing needs headroom or a bound without charging empty reads') do
  stream = BinDataBoundaryTests::Stream.new('a')
  reader = BinData::Reader.new(stream, BinData::Context.new(:max_bytes => 1))
  assert_false reader.at_end?
  assert_equal 'a'.b, reader.read(1)
  assert_raise(BinData::LimitError) { reader.at_end? }
  assert_equal [1], stream.calls
  bounded_stream = BinDataBoundaryTests::Stream.new('a')
  bounded = BinData::Reader.new(bounded_stream, BinData::Context.new(:max_bytes => 1), :length => 1)
  assert_equal 'a'.b, bounded.read(1)
  assert_true bounded.at_end?
  assert_equal [1], bounded_stream.calls
  empty_stream = BinDataBoundaryTests::Stream.new('')
  zero = BinData::Reader.new(empty_stream, BinData::Context.new(:max_bytes => 0))
  assert_raise(BinData::LimitError) { zero.at_end? }
  assert_equal [], empty_stream.calls
  empty_context = BinData::Context.new(:max_bytes => 1)
  empty = BinData::Reader.new(empty_stream, empty_context)
  assert_true empty.at_end?
  assert_equal 0, empty_context.bytes
  assert_true BinData::Reader.new('', BinData::Context.new(:max_bytes => 0)).at_end?
end

assert('lookahead survives zero-length regions and rejected reads without double charging') do
  context = BinData::Context.new(:max_bytes => 1)
  reader = BinData::Reader.new(BinDataBoundaryTests::Stream.new('ab'), context)
  assert_false reader.at_end?
  child = reader.subreader(0)
  assert_true child.at_end?
  assert_raise(BinData::TruncatedError) { child.read(1) }
  child.finish
  assert_raise(BinData::LimitError) { reader.read(2) }
  assert_equal 0, reader.offset
  assert_equal 'a'.b, reader.read(1)
  assert_equal 1, context.bytes
end

assert('bounded child seeks preserve no-op lookahead and discard it on repositioning') do
  context = BinData::Context.new(:max_bytes => 4)
  stream = BinDataBoundaryTests::SeekStream.new('abc')
  reader = BinData::Reader.new(stream, context)
  assert_false reader.at_end?
  child = reader.subreader(2)
  assert_equal 0, child.seek(0)
  assert_equal 'a'.b, child.read(1)
  assert_equal 1, context.bytes
  child.close
  assert_false reader.at_end?
  next_child = reader.subreader(2)
  assert_equal 1, next_child.seek(1)
  assert_equal 'c'.b, next_child.read(1)
  next_child.finish
  assert_equal 3, reader.offset
  assert_equal 3, context.bytes
  assert_equal 1, context.seeks
  assert_true reader.at_end?
  assert_equal 3, context.bytes
end

assert('lookahead rejects malformed streams and does not hide their own truncation exceptions') do
  ['ab', 7, BinData::TruncatedError.new('source failure')].each do |result|
    context = BinData::Context.new({})
    reader = BinData::Reader.new(BinDataBoundaryTests::BrokenStream.new(result), context)
    expected = result.is_a?(Exception) ? BinData::TruncatedError : BinData::DecodeError
    assert_raise(expected) { reader.at_end? }
    assert_equal 0, reader.offset
    assert_equal 0, context.bytes
  end
end

assert('position capture follows implicit byte alignment and bit-order changes') do
  writer = BinData::Writer.new(BinData::Context.new({}))
  result, position = writer.capture_position { writer.write_bits(5, 3) }
  assert_equal 3, result
  assert_equal 0, position
  _, position = writer.capture_position { writer.write_bits(2, 2, :little) }
  assert_equal 8, position
  _, position = writer.capture_position { writer.write('x') }
  assert_equal 16, position
  assert_equal "\xa0\x02x".b, writer.bytes
  reader = BinData::Reader.new(writer.bytes, BinData::Context.new({}))
  assert_equal [5, 0], reader.capture_position { reader.read_bits(3) }
  assert_equal [2, 8], reader.capture_position { reader.read_bits(2, :little) }
  assert_equal ['x'.b, 16], reader.capture_position { reader.read(1) }
end

assert('position capture shares nested-region origins and unwinds failed observers') do
  reader = BinData::Reader.new('abc', BinData::Context.new({}))
  reader.skip(1)
  value, position = reader.capture_position do
    reader.with_region(1) do |child|
      assert_equal 8, child.bit_position
      assert_equal 1, child.absolute_offset
      child.read(1)
    end
  end
  assert_equal 'b'.b, value
  assert_equal 8, position
  assert_raise(BinData::TruncatedError) { reader.capture_position { reader.read(2) } }
  assert_equal ['c'.b, 16], reader.capture_position { reader.read(1) }
  assert_equal [7, 24], reader.capture_position { 7 }
end

assert('failed exact reads retain old record values and their measured positions') do
  klass = Class.new(BinData::Record) do
    uint8 :count
    array :items, :type => :uint8, :initial_length => :count
    uint8 :tail
  end
  record = klass.read_exact("\x01\x08\x09".b)
  assert_equal 2, record.field_offset(:tail)
  assert_raise(BinData::DecodeError) { record.read_exact("\x02\x05\x06\x07\x08".b) }
  assert_equal({:count => 1, :items => [8], :tail => 9}, record.snapshot)
  assert_equal 2, record.field_offset(:tail)
  record.count = 2
  assert_raise(BinData::EncodeError) { record.to_binary_s }
  assert_equal 2, record.field_offset(:tail)
  record.items << 10
  assert_equal record, record.measure_layout!
  assert_equal 3, record.field_offset(:tail)
end

assert('offset options are strict and standalone array children measure their parent layout') do
  child = Class.new(BinData::Record) do
    uint8 :octet
  end
  values = BinData::Array.new([{:octet => 1}, {:octet => 2}], :type => child, :initial_length => 2)
  assert_equal 1, values[1].abs_offset
  assert_equal 1, values[1].rel_offset
  assert_equal 1, values[1].field_offset(:octet, :absolute => true)
  assert_equal 0, values[1].field_offset(:octet)
  assert_raise(ArgumentError) { values[1].field_offset(:octet, :absolute => 1) }
  assert_raise(ArgumentError) { values[1].field_bit_offset(:octet, :unknown => true) }
  assert_raise(ArgumentError) { values[1].field_offset(:missing) }
end
