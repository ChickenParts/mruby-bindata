# Bounded byte I/O

`BinData::Reader` and `BinData::Writer` provide the byte cursor used by records and
standalone values. A cursor owns a position and, when known, a byte boundary. It
shares a `BinData::Context` with its nested regions so that reading backwards or
rewriting bytes cannot reset an operation's resource limits.

The cursor accepts caller-owned strings or blocking read streams. It does not
open or close files or require a socket library. Explicit EOF-array schemas can
read unknown-size streams under shared byte/element limits. `Writer` can build
an in-memory result or emit directly to a caller-owned blocking stream.
`Record#write` buffers by default; `write_direct` opts into incremental output.

## Reading

```ruby
context = BinData::Context.new(:max_bytes => 1024)
reader = BinData::Reader.new("\x03abcTAIL".b, context)

length = reader.read(1).getbyte(0)
payload = reader.with_region(length) do |region|
  region.read_remaining
end

# payload == "abc"
# reader.offset == 4
# reader.remaining == 4
# context.bytes == 4
```

A root reader starts at offset zero relative to the source's position when the
reader is constructed. For a file initially positioned at byte 100, reader
offset 7 refers to file byte 107. Byte offsets remain byte based in mruby builds
with UTF-8 string support; `bit_position` separately reports exact bit progress.

| Source | Known length | Seeking |
| --- | --- | --- |
| String | Its initial byte size | Within its bounds |
| Stream with usable `pos` and `size`, or `pos` and `stat.size` | Size minus its initial position | If `seek` is also available |
| Stream with an explicit `:length` | The supplied length | If both `pos` and `seek` work |
| Stream providing only `read(n)` | Unknown | Unavailable |

`IO` objects such as pipes may advertise `pos` and `seek` while rejecting those
operations. They remain usable for forward reading. A usable position without
an available size does not imply a known remaining length. Source sizes are
snapshots taken at cursor construction; callers must keep the source stable
while using the cursor.

For a stream whose size is unknown, supply a boundary when the format provides
one:

```ruby
reader = BinData::Reader.new(stream, context, :length => payload_size)
bytes = reader.read_remaining
```

An explicit length must be a nonnegative integer and fit the remaining byte
budget before the source is touched. When the source's size is known, a declared
length larger than the source is rejected immediately. For other sources,
missing bytes are detected by exact reads.

### Reader API

| Method | Behavior |
| --- | --- |
| `read(count)` | Return exactly `count` bytes. Loop over short reads; raise `TruncatedError` at premature EOF. |
| `read_remaining` | Read exactly the known remaining length. Raise `CapabilityError` when size is unknown. |
| `skip(count)` | Read and discard bytes in chunks of at most 4,096 bytes. Padding must exist and counts toward the byte budget. |
| `offset` | Position relative to this cursor's start. |
| `absolute_offset` | Bytes touched relative to the root cursor's origin, including within regions. |
| `bit_position` | Exact consumed bit position relative to the root cursor's origin. |
| `length` | Declared or discovered bound, or `nil` when unknown. |
| `remaining` | `length - offset`, or `CapabilityError` when unknown. |
| `bounded?` | Whether the cursor has a known length. |
| `eof?` | Byte-oriented boundary check. On an unbounded stream, buffered lookahead returns false; observed EOF returns true; otherwise raise `CapabilityError`. It does not fetch input. |
| `at_end?` | Bit-aware EOF check, with at most one byte of lookahead on an unknown-size stream. Remaining packed bits prevent EOF. |
| `read_bits(width, order = :big)` | Consume packed bits using the shared byte budget. |
| `align_byte` | Discard unread bits in the current byte; do not consume another byte. |
| `seekable?` | Whether bounded seeking is available. |
| `seek(position, whence = :start)` | Seek relative to `:start`, `:current`, or `:end`. The corresponding integers `0`, `1`, and `2` are accepted. |
| `subreader(length)` | Create an exclusively active child region. |
| `with_region(length, options = {}) { ... }` | Create a child, yield it, finish it, and release it. Return the block's result. |
| `finish(:exact => true)` | Require the position to be at the region's end, then release it. |
| `finish(:exact => false)` | Consume the remaining bytes before releasing the region. |
| `close` | Abort this cursor and any active descendants at the current position. Do not close the source. |

A seek may reach the position exactly one byte past the final byte, namely
`length`, but cannot leave the cursor's bounds. A seek does not allocate padding
or count unread bytes as visited. The next read still consumes its own budget.
The `exact` policy checks the final position, not whether every byte was visited;
formats with explicit seeks can deliberately skip bytes.

Underlying streams must make forward progress and return no more bytes than
requested. Returning `nil` or an empty string while an exact read still needs
bytes is EOF. Returning a non-string or too much data is a `DecodeError`.

### EOF lookahead and budgets

`at_end?` can probe an unknown-size stream without advancing its logical cursor.
A fetched byte counts against `max_bytes` immediately and is buffered until
the next consuming read. Consuming that byte does not charge it again. Repeated
probes reuse it, and nested regions share the same lookahead. A real seek drops
the lookahead; a no-op seek preserves it. An empty EOF probe adds no byte charge.

The probe must first reserve capacity for one byte because it cannot know
whether input remains. An unknown-size stream at its exact byte budget therefore
raises `LimitError` on a further probe. Supply a known enclosing length or allow
one byte of probing headroom. A known boundary needs no physical probe.

`at_end?` returns false while a partial byte contains unread bits, even if the
byte-oriented `eof?` returns true. Packed EOF arrays can consume those bits;
schemas that intend them as padding should explicitly align before a byte
array tail. See [array modes](arrays.md) and [byte arrays](array-values.md).

## Nested regions

A region is a live view of its parent's source. It does not eagerly copy the
region or charge its bytes twice. Its local offset begins at zero. Child reads
and seeks update every ancestor's position, but the parent cannot be operated
on until its active child is finished or closed. Siblings therefore cannot race
to change the same stream position.

Nested regions cannot escape their immediate parent or any ancestor, including
by seeking. A bounded child provides `remaining` even when its parent is an
unknown-size forward stream.

The default `:exact => true` policy requires the region's final position to be at
its end. `:exact => false` consumes unread padding. Both policies reject missing
bytes or reads beyond the boundary. This is deliberately stricter than upstream
BinData's buffer behavior, which can accept missing trailing padding in some
cases. Writers also reject overlong children instead of truncating their output.
The comparison is pinned to [upstream BinData 3.0.1's buffer implementation](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/buffer.rb).

```ruby
reader.with_region(16, :exact => false) do |region|
  header = region.read(4)
  # The remaining 12 bytes are consumed and budgeted before returning.
end
```

A direct failed `finish` leaves the child open, allowing the caller to consume
the remainder and retry. The block form always releases its child, even if the
block or final exact-consumption check raises. It leaves the parent at the
actual position reached and performs no extra I/O during exception cleanup.
Closing an outer region also invalidates its descendants.

Reads on a blocking stream are not transactional: if a source yields two bytes
and then ends during a three-byte request, the cursor and budget advance by two.
Record decoding still uses a separate temporary value so a failed decode does
not partially replace the target record.

## Writing and backpatching

Writers share the same local offsets, child ownership, `with_region`, `finish`,
and `close` rules. Use `subwriter(length)` for a direct child. The optional
`:length` constructor argument establishes a hard output boundary.

```ruby
context = BinData::Context.new(:max_bytes => 1024)
writer = BinData::Writer.new(context)
writer.write("\0\0".b)
writer.with_region(3) { |region| region.write('abc') }

writer.seek(0)
writer.write("\x03\0".b)
writer.seek(0, :end)

# writer.bytes == "\x03\0abc"
# writer.offset == 5
# writer.extent == 5
# context.bytes == 7: five initial bytes plus two overwritten bytes.
```

| Method | Behavior |
| --- | --- |
| `write(bytes)` | Write a binary string at the current position and return its byte count. Enforce bounds before mutation. |
| `bytes` | Return a detached binary string containing this cursor's initialized output. |
| `extent` | Number of initialized bytes visible inside this cursor, independent of its current position. |
| `seek(position, whence = :start)` | Move within initialized output. `:end` refers to the current extent. Sparse seeks are rejected. |
| `remaining` | Remaining declared region capacity; unavailable on an unbounded root writer. |
| `write_bits(value, width, order = :big)` | Fill packed bits, charging a touched byte once; unused final bits are zero. |
| `align_byte` | Finish the partial byte without adding a whole byte. |
| `finish(:exact => false)` | Fill the remaining declared region with zero bytes, charging the shared budget. |

Output can extend at the current end, or overwrite existing bytes. A child can
only see and overwrite bytes inside its own bounds. A writer never fills an
arbitrarily large gap as a side effect of a seek. To reserve space, explicitly
write bounded padding or use a region with `:exact => false`.

## Direct output streams

Pass the destination before the Context to create a direct writer:

```ruby
context = BinData::Context.new(:max_bytes => 1024,
                               :max_output_extent => 512)
writer = BinData::Writer.new(stream, context)
record.write(writer)
writer.align_byte
# Or use record.write_direct(stream, limits), which finishes the partial byte.
```

The stream must provide blocking `write(bytes)` returning a positive byte count
no larger than the supplied String. Short writes are completed in a loop. A
usable `pos` and `seek` enable backpatching within initialized output. The
initial stream position is offset zero for this writer; prefixes before that
position remain outside its address space. Existing file contents after that
origin are not assumed to have been initialized by the writer.

Direct output retains at most one pending packed byte. Adjacent standalone bit
values can share that byte when written through the same writer. Byte I/O,
explicit alignment, region completion and seeks flush it. `close` aborts any
unwritten partial byte; it does not close the stream. Its reserved byte remains
charged against the work budget. `bytes` raises `CapabilityError` because the
complete output is not retained in memory; `extent` remains available.

Bounds are checked before output begins for each write. Successful short-write
chunks advance the confirmed cursor and shared counters. Stream exceptions or
invalid write counts poison the sink so subsequent writes fail explicitly.
An exception cannot roll back output already accepted by the caller's stream.
Delayed passes use the same sink and budgets, including gap padding and
overwrites; see [delayed I/O](delayed-io.md).

## Standalone bounded values

`BinData::Buffer`, `BinData::Rest` and `BinData::CountBytesRemaining` use the same
descriptors as their record declarations. Buffer subclasses may contain inline
fields and inherited parameters. For example:

```ruby
buffer = BinData::Buffer.new(4660, :type => :uint16le, :length => 2)
buffer.to_binary_s # => "\x34\x12"
buffer.num_bytes  # => 2 (declared region size)
buffer.raw_num_bytes # => 2 (child's encoded size)
BinData::Rest.read("a\0b").snapshot # => "a\0b"
BinData::CountBytesRemaining.read('abc').snapshot # => 3
```

Rest and remaining-byte counts require a known input bound. CountBytesRemaining
occupies zero wire bytes. Buffer output retains strict exactness by default;
`:exact => false` explicitly pads the remaining region. A size query reports
the declared Buffer length but does not relax actual serialization validation.

## Resource accounting

All cursors and descendants share their context. Its limits are fixed at
construction.

| Limit or counter | Meaning |
| --- | --- |
| `max_bytes` | Maximum cumulative bytes actually read or written. Rereads, overwrites, skipped padding, and generated zero padding all count. |
| `context.bytes` | Bytes consumed so far by those operations. |
| `max_seeks` | Maximum nontrivial seeks, default 65,536. No-op seeks do not spend this budget. Failed underlying seek attempts still do. |
| `context.seeks` | Seek attempts charged so far. |
| `max_output_extent` | Greatest initialized output endpoint, default 16 MiB, independently of cumulative overwrite work. |
| `max_deferred_tasks` | Maximum registered/repeated deferred passes, default 4,096. |
| `max_scan_bytes` | Maximum candidate positions examined by scans, default 16 MiB. |
| `max_depth` | Maximum nested cursor-region depth. This cap is checked separately from record traversal depth and applies even to zero-length regions. |
| `context.remaining_elements` | Unspent shared array-element budget for bounded lazy value construction. |

The byte budget is a work and logical-payload bound, not an exact measurement of
the Ruby heap. Each new read or write must fit the remaining byte budget, and
cumulative writes bound the initialized output extent. All requested sizes and
region lengths are checked before payload allocation or stream reads. Read assembly and detached output strings
can temporarily hold additional copies. Caller-owned input strings and files
are not charged as newly allocated payload, and seeking in a large existing
input does not allocate its skipped extent.

Code using the low-level cursor must keep its source exclusive. For sources
with a usable `pos`, moving the stream externally is detected and raises
`CursorError`. For forward-only sources that cannot report their position, the
caller must enforce that exclusivity.

## Current boundaries

These APIs cover shared byte/bit cursors and bounded buffered output. Format
padding, alignment and actual field positions are described in [layout](layout.md).
Delayed field I/O, transform adapters, direct seekable output streams, and transactional
rollback of underlying I/O are separate backlog work. Unknown-size streams need
an explicit enclosing length for rest/remaining operations; there is no implicit
unbounded read-to-EOF fallback.
