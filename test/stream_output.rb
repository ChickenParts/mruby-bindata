module BinDataStreamTests
  class Forward
    attr_reader :bytes, :calls
    def initialize(chunk = 2)
      @bytes, @calls, @chunk = ''.b, [], chunk
    end
    def write(bytes)
      @calls << bytes.bytesize
      count = bytes.bytesize < @chunk ? bytes.bytesize : @chunk
      @bytes << bytes.byteslice(0, count)
      count
    end
  end

  class Seekable
    attr_reader :bytes, :pos
    def initialize(prefix = ''.b)
      @bytes, @pos = prefix.dup, prefix.bytesize
    end
    def write(bytes)
      count = bytes.bytesize > 2 ? 2 : bytes.bytesize
      @bytes[@pos, count] = bytes.byteslice(0, count)
      @pos += count
      count
    end
    def seek(position, origin)
      raise ArgumentError, 'expected absolute position' unless origin == 0
      @pos = position
      0
    end
  end

  class Failing < Forward
    def write(bytes)
      raise RuntimeError, 'output failure' unless @bytes.empty?
      super
    end
  end

  class Invalid
    def write(bytes); 0; end
  end

  class FailingSeekable < Seekable
    def write(bytes)
      raise RuntimeError, 'delayed output failure' if @pos >= 6
      super
    end
  end
end

assert('delayed records write directly with short writes gaps and nonzero stream origins') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :data_offset
    uint8 :data_length
    delayed_io :payload, :read_abs_offset => :data_offset,
               :type => [:string, { :length => :data_length }]
  end
  record = klass.new(:data_offset => 4, :data_length => 3, :payload => 'abc')
  sink = BinDataStreamTests::Seekable.new('PREFIX')
  context = BinData::Context.new(:max_bytes => 7)
  writer = BinData::Writer.new(sink, context)
  assert_equal record, record.write(writer)
  assert_equal "PREFIX\x04\x03\0\0abc".b, sink.bytes
  assert_equal 13, sink.pos
  assert_equal 7, writer.offset
  assert_equal 7, context.bytes
  assert_equal 4, record.field_offset(:payload)
end

assert('failed direct delayed output keeps the original exception and charges confirmed writes') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    uint8 :data_offset
    uint8 :data_length
    delayed_io :payload, :read_abs_offset => :data_offset,
               :type => [:string, { :length => :data_length }]
  end
  record = klass.new(:data_offset => 4, :data_length => 4, :payload => 'abcd')
  sink = BinDataStreamTests::FailingSeekable.new
  context = BinData::Context.new({})
  writer = BinData::Writer.new(sink, context)
  begin
    record.write(writer)
    assert_true false
  rescue RuntimeError => error
    assert_equal 'delayed output failure', error.message
  end
  assert_equal "\x04\x04\0\0ab".b, sink.bytes
  assert_equal 6, context.bytes
  assert_raise(BinData::CursorError) { writer.write('x') }
end

assert('direct delayed packed payloads flush and restore a byte-aligned continuation') do
  klass = Class.new(BinData::Record) do
    auto_call_delayed_io
    bit3 :flags
    delayed_io :payload, :read_abs_offset => 2, :type => :bit3
  end
  record = klass.new(:flags => 5, :payload => 3)
  sink = BinDataStreamTests::Seekable.new
  record.write_direct(sink)
  assert_equal "\xa0\0\x60".b, sink.bytes
  assert_equal 3, sink.pos
end

assert('direct writers loop over short writes and retain no complete output buffer') do
  sink = BinDataStreamTests::Forward.new(2)
  context = BinData::Context.new(:max_bytes => 6)
  writer = BinData::Writer.new(sink, context)
  assert_true writer.is_a?(BinData::StreamWriter)
  assert_equal 6, writer.write('abcdef')
  assert_equal 'abcdef'.b, sink.bytes
  assert_equal [6, 4, 2], sink.calls
  assert_equal 6, writer.offset
  assert_equal 6, writer.extent
  assert_equal 6, context.bytes
  assert_false writer.seekable?
  assert_raise(BinData::CapabilityError) { writer.bytes }
  assert_raise(BinData::CapabilityError) { writer.seek(0) }
end

assert('direct packed output stages one byte and charges it once across bit fields') do
  sink = BinDataStreamTests::Forward.new
  context = BinData::Context.new(:max_bytes => 2)
  writer = BinData::Writer.new(sink, context)
  writer.write_bits(5, 3)
  assert_equal ''.b, sink.bytes
  assert_equal 1, context.bytes
  assert_equal 3, writer.bit_position
  writer.write_bits(3, 2)
  assert_equal ''.b, sink.bytes
  writer.write_bits(2, 3)
  assert_equal "\xba".b, sink.bytes
  assert_equal 1, context.bytes
  writer.write('x')
  assert_equal "\xbax".b, sink.bytes
  assert_equal 2, context.bytes
  assert_equal 16, writer.bit_position
end

assert('direct little bit order and explicit flush preserve literal bytes') do
  sink = BinDataStreamTests::Forward.new
  writer = BinData::Writer.new(sink, BinData::Context.new({}))
  writer.write_bits(5, 3, :little)
  writer.write_bits(3, 2, :little)
  writer.flushbits
  writer.write_bits(5, 3, :big)
  writer.flush
  assert_equal "\x1d\xa0".b, sink.bytes
  assert_equal 2, writer.extent
end

assert('direct writer bounds are checked before flushing a partial byte') do
  sink = BinDataStreamTests::Forward.new
  context = BinData::Context.new(:max_bytes => 1)
  writer = BinData::Writer.new(sink, context, :length => 1)
  writer.write_bits(5, 3)
  assert_raise(BinData::LimitError) { writer.write('a') }
  assert_equal ''.b, sink.bytes
  assert_equal 3, writer.bit_position
  writer.write_bits(1, 5)
  assert_equal "\xa1".b, sink.bytes
  writer.finish
  assert_true writer.closed?
end

assert('direct seekable output uses a relative origin and budgets every overwrite') do
  sink = BinDataStreamTests::Seekable.new('prefix')
  context = BinData::Context.new(:max_bytes => 7, :max_seeks => 2)
  writer = BinData::Writer.new(sink, context)
  writer.write("\0\0abc".b)
  assert_equal 0, writer.seek(0)
  writer.write("\x03\0".b)
  assert_equal 5, writer.seek(0, :end)
  assert_equal "prefix\x03\0abc".b, sink.bytes
  assert_equal 5, writer.extent
  assert_equal 7, context.bytes
  assert_equal 2, context.seeks
  assert_raise(BinData::EncodeError) { writer.seek(6) }
end

assert('direct writer regions share positions and finish bounded padding') do
  sink = BinDataStreamTests::Forward.new
  context = BinData::Context.new(:max_bytes => 5)
  writer = BinData::Writer.new(sink, context)
  writer.write('ab')
  child = writer.subwriter(3)
  assert_raise(BinData::CursorError) { writer.write('x') }
  child.write_bits(5, 3)
  assert_equal 19, child.bit_position
  assert_raise(BinData::EncodeError) { child.finish }
  child.finish(:exact => false)
  assert_equal "ab\xa0\0\0".b, sink.bytes
  assert_equal 5, writer.offset
  assert_equal 5, context.bytes
end

assert('aborting direct regions discards unwritten partial bits without hidden I/O') do
  sink = BinDataStreamTests::Forward.new
  context = BinData::Context.new(:max_bytes => 2)
  writer = BinData::Writer.new(sink, context)
  child = writer.subwriter(1)
  child.write_bits(5, 3)
  child.close
  assert_equal ''.b, sink.bytes
  assert_equal 0, writer.offset
  assert_equal 1, context.bytes
  writer.write('x')
  assert_equal 'x'.b, sink.bytes
  assert_equal 2, context.bytes
end

assert('direct output failures preserve confirmed progress and prevent cursor reuse') do
  sink = BinDataStreamTests::Failing.new(2)
  context = BinData::Context.new({})
  writer = BinData::Writer.new(sink, context)
  assert_raise(RuntimeError) { writer.write('abcd') }
  assert_equal 'ab'.b, sink.bytes
  assert_equal 2, writer.offset
  assert_equal 2, context.bytes
  assert_raise(BinData::CursorError) { writer.write('ef') }
  invalid = BinData::Writer.new(BinDataStreamTests::Invalid.new, BinData::Context.new({}))
  assert_raise(BinData::EncodeError) { invalid.write('x') }
  assert_equal 0, invalid.offset
end

assert('output extent is independent of cumulative work and applies to both writers') do
  [nil, BinDataStreamTests::Seekable.new].each do |sink|
    context = BinData::Context.new(:max_bytes => 10, :max_output_extent => 2)
    writer = sink ? BinData::Writer.new(sink, context) : BinData::Writer.new(context)
    writer.write('ab')
    writer.seek(0)
    writer.write('cd')
    assert_raise(BinData::LimitError) { writer.write('x') }
    assert_equal 4, context.bytes
    assert_equal 2, writer.extent
    assert_equal 'cd'.b, sink ? sink.bytes : writer.bytes
  end
end

assert('packed output preflights the complete extent before mutating either writer') do
  [nil, BinDataStreamTests::Seekable.new].each do |sink|
    context = BinData::Context.new(:max_bytes => 10, :max_output_extent => 1)
    writer = sink ? BinData::Writer.new(sink, context) : BinData::Writer.new(context)
    assert_raise(BinData::LimitError) { writer.write_bits(0x1234, 16) }
    assert_equal 0, writer.offset
    assert_equal 0, context.bytes
    assert_equal ''.b, sink ? sink.bytes : writer.bytes
  end
end

assert('records serialize directly through bounded writers with literal layout bytes') do
  klass = Class.new(BinData::Record) do
    bit3 :flags
    uint16be :number, :byte_align => 4, :pad_byte => 0xff
  end
  record = klass.new(:flags => 5, :number => 0x1234)
  sink = BinDataStreamTests::Forward.new(1)
  assert_equal record, record.write_direct(sink)
  assert_equal "\xa0\xff\xff\xff\x12\x34".b, sink.bytes
  assert_equal 4, record.field_offset(:number)
  writer = BinData::Writer.new(BinDataStreamTests::Forward.new, BinData::Context.new({}))
  assert_raise(ArgumentError) { record.write(writer, :max_bytes => 100) }
end
