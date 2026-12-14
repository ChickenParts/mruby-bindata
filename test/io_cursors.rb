# Cursor conformance runs unchanged on CRuby and the supported mruby builds.
module BinDataIOTest
  class ForwardStream
    attr_reader :offset, :calls

    def initialize(bytes, chunk = 2)
      @bytes, @chunk, @offset, @calls = bytes, chunk, 0, []
    end

    def read(count)
      @calls << count
      return nil if @offset >= @bytes.bytesize
      count = @chunk if count > @chunk
      result = @bytes.byteslice(@offset, count)
      @offset += result.bytesize
      result
    end
  end

  class SeekStream < ForwardStream
    def pos
      @offset
    end

    def size
      @bytes.bytesize
    end

    def seek(position, origin)
      raise ArgumentError, 'test source requires absolute seek' unless origin == 0
      @offset = position
      0
    end
  end

  class UnknownSizeStream < SeekStream
    def size
      nil
    end
  end

  class PipeStream < ForwardStream
    def pos
      raise RuntimeError, 'position is unavailable'
    end

    def seek(position, origin)
      raise RuntimeError, 'seeking is unavailable'
    end
  end

  class RejectedSeek < SeekStream
    def seek(position, origin)
      raise RuntimeError, 'seeking is unavailable'
    end
  end

  class BadSeek < SeekStream
    def seek(position, origin)
      @offset = position + 1
      0
    end
  end

  class OversizedRead
    def read(count)
      'X' * (count + 1)
    end
  end

  class NonStringRead
    def read(count)
      7
    end
  end

  class BadPosition < SeekStream
    def pos
      -1
    end
  end

  class BadSize < SeekStream
    def size
      1.5
    end
  end
end

assert('reader cursors expose bounded remaining bytes and exact byte offsets') do
  context = BinData::Context.new({})
  reader = BinData::Reader.new("A\xc3\xa9B", context)
  assert_equal 4, reader.remaining
  assert_equal 0, reader.offset
  assert_true reader.bounded?
  assert_true reader.seekable?
  assert_false reader.eof?
  assert_equal "A\xc3".b, reader.read(2)
  assert_equal 2, reader.remaining
  assert_equal "\xa9B".b, reader.read_remaining
  assert_true reader.eof?
  assert_equal ''.b, reader.read(0)
  assert_equal 4, context.bytes
end

assert('string reader rejects a request crossing its bound before advancing') do
  context = BinData::Context.new({})
  reader = BinData::Reader.new('abc', context)
  reader.read(1)
  assert_raise(BinData::TruncatedError) { reader.read(3) }
  assert_equal 1, reader.offset
  assert_equal 1, context.bytes
  assert_equal 'bc'.b, reader.read(2)
end

assert('reader seeks accept byte-relative start current and end origins') do
  reader = BinData::Reader.new('abcdef', BinData::Context.new({}))
  assert_equal 3, reader.seek(3)
  assert_equal 'd'.b, reader.read(1)
  assert_equal 2, reader.seek(-2, :current)
  assert_equal 'c'.b, reader.read(1)
  assert_equal 5, reader.seek(-1, :end)
  assert_equal 'f'.b, reader.read(1)
  assert_equal 0, reader.seek(0, 0)
  assert_equal 6, reader.seek(0, 2)
  assert_true reader.eof?
  assert_raise(BinData::DecodeError) { reader.seek(7) }
  assert_raise(BinData::DecodeError) { reader.seek(-1) }
  assert_raise(ArgumentError) { reader.seek(0, :unknown) }
  assert_raise(ArgumentError) { reader.seek(0.5) }
  assert_equal 6, reader.offset
end

assert('backward reads spend the same shared byte budget again') do
  context = BinData::Context.new(:max_bytes => 3)
  reader = BinData::Reader.new('abc', context)
  assert_equal 'ab'.b, reader.read(2)
  reader.seek(0)
  assert_raise(BinData::LimitError) { reader.read(2) }
  assert_equal 0, reader.offset
  assert_equal 2, context.bytes
  assert_equal 'a'.b, reader.read(1)
  assert_equal 3, context.bytes
end

assert('seeks have a shared work budget independent of bytes') do
  context = BinData::Context.new(:max_seeks => 1)
  reader = BinData::Reader.new('abc', context)
  reader.seek(1)
  assert_equal 1, reader.seek(1)
  assert_raise(BinData::LimitError) { reader.seek(0) }
  assert_equal 1, reader.offset
  assert_equal 1, context.seeks
  assert_equal 0, context.bytes
end

assert('reader handles short blocking reads without treating them as EOF') do
  source = BinDataIOTest::ForwardStream.new('abcdef', 1)
  reader = BinData::Reader.new(source, BinData::Context.new({}), :length => 6)
  assert_equal 'abcdef'.b, reader.read_remaining
  assert_equal [6, 5, 4, 3, 2, 1], source.calls
  assert_true reader.eof?
  assert_false reader.seekable?
end

assert('unknown stream length and unsupported seek remain distinct from EOF') do
  source = BinDataIOTest::ForwardStream.new('ab')
  reader = BinData::Reader.new(source, BinData::Context.new({}))
  assert_false reader.bounded?
  assert_raise(BinData::CapabilityError) { reader.remaining }
  assert_raise(BinData::CapabilityError) { reader.read_remaining }
  assert_raise(BinData::CapabilityError) { reader.eof? }
  assert_raise(BinData::CapabilityError) { reader.seek(0) }
  assert_equal [], source.calls
  assert_equal 'ab'.b, reader.read(2)
  assert_raise(BinData::TruncatedError) { reader.read(1) }
  assert_true reader.eof?
end

assert('explicit reader bounds are validated before calling the source') do
  source = BinDataIOTest::ForwardStream.new('abcdef')
  context = BinData::Context.new(:max_bytes => 2)
  assert_raise(BinData::LimitError) { BinData::Reader.new(source, context, :length => 3) }
  assert_equal [], source.calls
  assert_raise(ArgumentError) { BinData::Reader.new(source, context, :length => -1) }
  assert_raise(ArgumentError) { BinData::Reader.new(source, context, :length => nil) }
  assert_raise(ArgumentError) { BinData::Reader.new(source, context, :unknown => 0) }
  assert_raise(BinData::TruncatedError) { BinData::Reader.new('ab', BinData::Context.new({}), :length => 3) }
end

assert('explicit bounds restrict reads while leaving following stream data untouched') do
  source = BinDataIOTest::ForwardStream.new('abcd', 4)
  reader = BinData::Reader.new(source, BinData::Context.new({}), :length => 2)
  assert_equal 'ab'.b, reader.read_remaining
  assert_equal 2, source.offset
  assert_raise(BinData::TruncatedError) { reader.read(1) }
  assert_equal [2], source.calls
end

assert('a truncated blocking read accounts for all bytes actually obtained') do
  source = BinDataIOTest::ForwardStream.new('ab', 1)
  context = BinData::Context.new({})
  reader = BinData::Reader.new(source, context, :length => 3)
  assert_raise(BinData::TruncatedError) { reader.read(3) }
  assert_equal 2, reader.offset
  assert_equal 2, context.bytes
  assert_equal 1, reader.remaining
end

assert('seekable readers use the initial stream position as their origin') do
  source = BinDataIOTest::SeekStream.new('xxabcdef', 8)
  source.seek(2, 0)
  context = BinData::Context.new({})
  reader = BinData::Reader.new(source, context)
  assert_equal 6, reader.remaining
  reader.seek(2)
  assert_equal 'c'.b, reader.read(1)
  assert_equal 5, source.pos
  reader.seek(-1, :end)
  assert_equal 'f'.b, reader.read(1)
  assert_equal 8, source.pos
  assert_equal 2, context.bytes
end

assert('forward-only IO remains readable when pos and seek methods reject use') do
  source = BinDataIOTest::PipeStream.new('abc')
  reader = BinData::Reader.new(source, BinData::Context.new({}))
  assert_false reader.seekable?
  assert_raise(BinData::CapabilityError) { reader.remaining }
  assert_equal 'abc'.b, reader.read(3)
  bounded_source = BinDataIOTest::PipeStream.new('abcd')
  bounded = BinData::Reader.new(bounded_source, BinData::Context.new({}), :length => 3)
  assert_equal 'abc'.b, bounded.read_remaining
  assert_equal 3, bounded_source.offset
end

assert('a rejected underlying seek is reported as an unavailable capability') do
  source = BinDataIOTest::RejectedSeek.new('abc')
  reader = BinData::Reader.new(source, BinData::Context.new({}))
  assert_raise(BinData::CapabilityError) { reader.seek(1) }
  assert_false reader.seekable?
  assert_equal 0, reader.offset
  assert_equal 'a'.b, reader.read(1)
end

assert('unknown-size seekable streams need explicit bounds for seeking') do
  source = BinDataIOTest::UnknownSizeStream.new('abcdef')
  unknown = BinData::Reader.new(source, BinData::Context.new({}))
  assert_false unknown.seekable?
  assert_raise(BinData::CapabilityError) { unknown.seek(1) }
  bounded = BinData::Reader.new(source, BinData::Context.new({}), :length => 3)
  assert_true bounded.seekable?
  bounded.seek(2)
  assert_equal 'c'.b, bounded.read(1)
  assert_raise(BinData::DecodeError) { bounded.seek(4) }
end

assert('seekable sources changed outside their cursor fail explicitly') do
  source = BinDataIOTest::SeekStream.new('abcdef')
  reader = BinData::Reader.new(source, BinData::Context.new({}))
  reader.read(1)
  source.seek(3, 0)
  assert_raise(BinData::CursorError) { reader.read(1) }
  assert_equal 1, reader.offset
end

assert('malformed read contracts and invalid source metadata fail clearly') do
  assert_raise(BinData::DecodeError) do
    BinData::Reader.new(BinDataIOTest::OversizedRead.new, BinData::Context.new({})).read(1)
  end
  assert_raise(BinData::DecodeError) do
    BinData::Reader.new(BinDataIOTest::NonStringRead.new, BinData::Context.new({})).read(1)
  end
  assert_raise(BinData::DecodeError) do
    BinData::Reader.new(BinDataIOTest::BadPosition.new('abc'), BinData::Context.new({}))
  end
  assert_raise(BinData::DecodeError) do
    BinData::Reader.new(BinDataIOTest::BadSize.new('abc'), BinData::Context.new({}))
  end
  reader = BinData::Reader.new(BinDataIOTest::BadSeek.new('abc'), BinData::Context.new({}))
  assert_raise(BinData::DecodeError) { reader.seek(1) }
end

assert('reader regions provide local bounds and lock their parent until finished') do
  context = BinData::Context.new(:max_bytes => 6)
  reader = BinData::Reader.new('abcdef', context)
  reader.read(1)
  child = reader.subreader(3)
  assert_equal 3, child.remaining
  assert_equal 0, child.offset
  assert_raise(BinData::CursorError) { reader.read(1) }
  assert_raise(BinData::CursorError) { reader.seek(0) }
  assert_raise(BinData::CursorError) { reader.subreader(1) }
  assert_raise(BinData::TruncatedError) { child.read(4) }
  assert_equal 'bcd'.b, child.read(3)
  assert_equal 4, reader.offset
  assert_true child.finish.equal?(reader)
  assert_true child.closed?
  assert_raise(BinData::CursorError) { child.read(0) }
  assert_equal 'ef'.b, reader.read_remaining
  assert_equal 6, context.bytes
end

assert('nested reader regions cannot seek or read outside any ancestor') do
  context = BinData::Context.new({})
  reader = BinData::Reader.new('abcdef', context)
  reader.read(1)
  child = reader.subreader(4)
  child.read(1)
  grandchild = child.subreader(2)
  assert_equal 'cd'.b, grandchild.read_remaining
  assert_raise(BinData::DecodeError) { grandchild.seek(-1) }
  assert_raise(BinData::DecodeError) { grandchild.seek(3) }
  grandchild.seek(0)
  assert_equal 'cd'.b, grandchild.read_remaining
  grandchild.finish
  assert_equal 'e'.b, child.read_remaining
  child.finish
  assert_equal 'f'.b, reader.read_remaining
  assert_equal 8, context.bytes
end

assert('bounded subreaders expose remaining bytes even on unknown-size streams') do
  source = BinDataIOTest::ForwardStream.new('abcd', 4)
  context = BinData::Context.new({})
  reader = BinData::Reader.new(source, context)
  result = reader.with_region(3) do |child|
    assert_equal 3, child.remaining
    child.read_remaining
  end
  assert_equal 'abc'.b, result
  assert_equal 3, reader.offset
  assert_equal 'd'.b, reader.read(1)
  assert_equal 4, context.bytes
end

assert('zero-length regions finish without reading the source') do
  source = BinDataIOTest::ForwardStream.new('abc')
  reader = BinData::Reader.new(source, BinData::Context.new(:max_bytes => 0))
  reader.with_region(0) do |child|
    assert_equal 0, child.remaining
    assert_true child.eof?
    assert_equal ''.b, child.read_remaining
  end
  assert_equal [], source.calls
  assert_equal 0, reader.offset
end

assert('reader exact region failures release a block child at its actual position') do
  reader = BinData::Reader.new('abc', BinData::Context.new({}))
  child = nil
  assert_raise(BinData::DecodeError) do
    reader.with_region(2) do |region|
      child = region
      region.read(1)
    end
  end
  assert_true child.closed?
  assert_equal 1, reader.offset
  assert_equal 'bc'.b, reader.read_remaining
end

assert('a direct exact finish can be retried after consuming the remainder') do
  reader = BinData::Reader.new('abcd', BinData::Context.new({}))
  child = reader.subreader(3)
  child.read(1)
  assert_raise(BinData::DecodeError) { child.finish }
  assert_false child.closed?
  assert_equal 'bc'.b, child.read_remaining
  child.finish
  assert_equal 'd'.b, reader.read(1)
end

assert('non-exact reader regions validate and charge skipped padding') do
  context = BinData::Context.new(:max_bytes => 4)
  source = BinDataIOTest::ForwardStream.new('abcd', 4)
  reader = BinData::Reader.new(source, context)
  reader.with_region(3, :exact => false) { |child| child.read(1) }
  assert_equal 3, reader.offset
  assert_equal 3, context.bytes
  assert_equal 'd'.b, reader.read(1)
end

assert('missing region padding is truncation even when the nested value decoded') do
  source = BinDataIOTest::ForwardStream.new('a')
  reader = BinData::Reader.new(source, BinData::Context.new({}))
  assert_raise(BinData::TruncatedError) do
    reader.with_region(3, :exact => false) { |child| child.read(1) }
  end
  assert_equal 1, reader.offset
  assert_true reader.eof?
end

assert('aborting an outer region closes descendants and releases the parent') do
  reader = BinData::Reader.new('abc', BinData::Context.new({}))
  child = reader.subreader(2)
  grandchild = child.subreader(1)
  grandchild.read(1)
  child.close
  assert_true child.closed?
  assert_true grandchild.closed?
  assert_equal 'bc'.b, reader.read_remaining
end

assert('region limits reject huge lengths before any stream read or child creation') do
  source = BinDataIOTest::ForwardStream.new('abc')
  reader = BinData::Reader.new(source, BinData::Context.new(:max_bytes => 2))
  assert_raise(BinData::LimitError) { reader.subreader(1 << 100) }
  assert_raise(BinData::DecodeError) { reader.subreader(-1) }
  assert_equal [], source.calls
  assert_equal 'a'.b, reader.read(1)
end

assert('skip reads in bounded chunks and rejects oversized work before starting') do
  source = BinDataIOTest::ForwardStream.new('x' * 5000, 5000)
  context = BinData::Context.new(:max_bytes => 5000)
  reader = BinData::Reader.new(source, context)
  assert_raise(BinData::LimitError) { reader.skip(5001) }
  assert_equal [], source.calls
  reader.skip(5000)
  assert_equal [4096, 904], source.calls
  assert_equal 5000, context.bytes
end

assert('writer offsets extent and overwrite budgets are independent') do
  context = BinData::Context.new(:max_bytes => 8)
  writer = BinData::Writer.new(context)
  assert_equal 4, writer.write('abcd')
  assert_equal 4, writer.offset
  assert_equal 4, writer.extent
  writer.seek(1)
  writer.write('XY')
  assert_equal 'aXYd'.b, writer.bytes
  assert_equal 3, writer.offset
  assert_equal 4, writer.extent
  assert_equal 6, context.bytes
  writer.seek(0, :end)
  writer.write('ef')
  assert_equal 'aXYdef'.b, writer.bytes
  assert_equal 8, context.bytes
  writer.seek(0)
  assert_raise(BinData::LimitError) { writer.write('!') }
  assert_equal 'aXYdef'.b, writer.bytes
end

assert('writer snapshots are detached and byte indexed under UTF-8 builds') do
  writer = BinData::Writer.new(BinData::Context.new({}))
  writer.write("\xc3\xa9Z")
  writer.seek(1)
  writer.write('X')
  assert_equal "\xc3XZ".b, writer.bytes
  detached = writer.bytes
  detached << 'tail'
  assert_equal 3, writer.extent
  assert_equal "\xc3XZ".b, writer.bytes
end

assert('writer refuses sparse seeks and validates value types before mutation') do
  writer = BinData::Writer.new(BinData::Context.new({}))
  assert_raise(BinData::EncodeError) { writer.seek(1) }
  assert_raise(TypeError) { writer.write(7) }
  assert_equal ''.b, writer.bytes
  writer.write('a')
  assert_raise(BinData::EncodeError) { writer.seek(2) }
  assert_raise(BinData::EncodeError) { writer.seek(-1) }
  assert_equal 'a'.b, writer.bytes
end

assert('bounded writers fail atomically at their boundary') do
  context = BinData::Context.new(:max_bytes => 10)
  writer = BinData::Writer.new(context, :length => 3)
  writer.write('ab')
  assert_equal 1, writer.remaining
  assert_raise(BinData::EncodeError) { writer.write('cd') }
  assert_equal 2, context.bytes
  assert_equal 'ab'.b, writer.bytes
  writer.write('c')
  assert_equal 0, writer.remaining
end

assert('writer subregions cannot overwrite parent bytes outside their bounds') do
  context = BinData::Context.new({})
  writer = BinData::Writer.new(context)
  writer.write('abcdef')
  writer.seek(1)
  child = writer.subwriter(3)
  assert_raise(BinData::CursorError) { writer.write('!') }
  assert_raise(BinData::CursorError) { writer.bytes }
  assert_equal 'bcd'.b, child.bytes
  assert_equal 3, child.extent
  child.seek(2)
  child.write('X')
  assert_raise(BinData::EncodeError) { child.write('!') }
  assert_raise(BinData::EncodeError) { child.seek(4) }
  child.finish
  assert_equal 'abcXef'.b, writer.bytes
  assert_equal 4, writer.offset
  assert_equal 7, context.bytes
end

assert('nested writer regions share storage and charge each byte exactly once') do
  context = BinData::Context.new(:max_bytes => 6)
  writer = BinData::Writer.new(context)
  writer.write('a')
  writer.with_region(4) do |child|
    child.write('b')
    child.with_region(2) { |grandchild| grandchild.write('cd') }
    child.write('e')
  end
  writer.write('f')
  assert_equal 'abcdef'.b, writer.bytes
  assert_equal 6, context.bytes
  assert_equal 6, writer.offset
end

assert('non-exact writer regions add bounded zero padding') do
  context = BinData::Context.new(:max_bytes => 5)
  writer = BinData::Writer.new(context)
  writer.with_region(4, :exact => false) { |child| child.write('a') }
  writer.write('z')
  assert_equal "a\0\0\0z".b, writer.bytes
  assert_equal 5, context.bytes
end

assert('writer exact region failures unlock the parent without implicit padding') do
  writer = BinData::Writer.new(BinData::Context.new({}))
  child = nil
  assert_raise(BinData::EncodeError) do
    writer.with_region(3) do |region|
      child = region
      region.write('a')
    end
  end
  assert_true child.closed?
  assert_equal 1, writer.offset
  writer.write('b')
  assert_equal 'ab'.b, writer.bytes
end

assert('zero-length writer regions allocate no payload and remain bounded') do
  context = BinData::Context.new(:max_bytes => 0)
  writer = BinData::Writer.new(context)
  writer.with_region(0) do |child|
    assert_equal ''.b, child.bytes
    assert_equal 0, child.extent
    assert_raise(BinData::EncodeError, BinData::LimitError) { child.write('x') }
  end
  assert_equal ''.b, writer.bytes
  assert_equal 0, context.bytes
end

assert('zero-length reader and writer regions obey max_depth') do
  context = BinData::Context.new(:max_bytes => 0, :max_depth => 2)
  reader = BinData::Reader.new('', context)
  child = reader.subreader(0)
  grandchild = child.subreader(0)
  assert_raise(BinData::LimitError) { grandchild.subreader(0) }
  grandchild.finish
  child.finish
  reader.with_region(0) { |region| region.read(0) }

  writer = BinData::Writer.new(context)
  child = writer.subwriter(0)
  grandchild = child.subwriter(0)
  assert_raise(BinData::LimitError) { grandchild.subwriter(0) }
  child.close
  writer.with_region(0) { |region| region.write('') }

  zero = BinData::Reader.new('', BinData::Context.new(:max_depth => 0))
  assert_raise(BinData::LimitError) { zero.subreader(0) }
end

assert('cursor budgets and lifetime cannot be weakened after construction') do
  context = BinData::Context.new(:max_total_elements => 3)
  context.array(2)
  assert_equal 1, context.remaining_elements
  assert_raise(RuntimeError) { context.limits[:max_bytes] = 999_999_999 }
  writer = BinData::Writer.new(context)
  assert_raise(BinData::CapabilityError) { writer.remaining }
  assert_raise(ArgumentError) { writer.with_region(0, :exact => 0) {} }
  writer.close
  assert_raise(BinData::CursorError) { writer.write('') }
end
