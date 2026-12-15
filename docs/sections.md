# Sections and bounded transforms

`BinData::Section` describes a typed value whose encoded bytes pass through a
`BinData::IO::Transform`. The child schema describes the decoded representation.
The containing record continues after the encoded representation. Sections can
contain records, arrays, choices, buffers, bitfields, custom primitives, and
other sections.

The implementation includes an identity transform and a reversible XOR example.
Compression providers remain separate optional adapters; the section mechanism
does not require a compression library or a platform I/O gem.

## Standalone values and record declarations

```ruby
options = {
  :type => [:string, { :read_length => 5 }],
  :transform => lambda { BinData::Transform::Xor.new(255) }
}

text = BinData::Section.new('hello', options)
text.to_binary_s                 # "\x97\x9a\x93\x93\x90"
text.num_bytes                   # 5 encoded bytes
text.read("\x97\x9a\x93\x93\x90")
text.snapshot                    # "hello"
```

`transform` is a factory. It is evaluated for each read, write, and size
measurement, and must return a fresh `BinData::IO::Transform` instance. Proc,
Method, and UnboundMethod expressions use the same parameter rules as other
fields. A parameter Symbol can supply the factory's evaluated result. The XOR
key must be an Integer in `0..255`.

```ruby
class Packet < BinData::Record
  uint8 :key

  section :body, :length => 3,
    :transform => lambda { BinData::Transform::Xor.new(key) } do
    uint16be :identifier
    uint8 :flags
  end

  uint8 :trailer
end

packet = Packet.new(
  :key => 255,
  :body => { :identifier => 0x1234, :flags => 0x56 },
  :trailer => 7
)

packet.to_binary_s       # "\xff\xed\xcb\xa9\x07"
packet.body.identifier  # 4660
packet.body.flags = 9
packet.body.num_bytes    # encoded size of the body
packet.body.snapshot     # plain child snapshot
```

A section field retains a small value object so that `num_bytes`, `read`,
`write`, and `to_binary_s` refer to the encoded representation. Child accessors
and ordinary value methods delegate to its decoded child. `snapshot` returns
the child's ordinary Ruby value. `value` explicitly accesses that child.
Standalone `Section#value` also exposes the child.

Subclasses can declare their child schema and default factory:

```ruby
class Header < BinData::Section
  default_parameter :transform => lambda { BinData::Transform::Identity.new }
  uint16le :identifier
  uint8 :flags
end

Header.new({ :identifier => 4660, :flags => 7 }, {}).to_binary_s
# "\x34\x12\x07"
```

As with other compound blocks, one declaration describes that single child;
multiple declarations describe a struct. Use an explicit `struct` block when
a one-field struct is intended. Inherited declarations and parameter schemas
lock when used, and each instance retains independent values.

## Encoded and decoded extents

| Parameter | Meaning |
| --- | --- |
| `type` | Required child descriptor, or the child supplied by an inline block. |
| `transform` | Required factory returning a fresh transform. |
| `length` | Exact encoded region in the parent cursor. Required when reading through a transform that changes stream length. |
| `decoded_length` | Optional exact decoded extent. It also supplies a bound for decoded `rest`, remaining-byte counts, and similar children. |

Lengths accept nonnegative Integers and the usual lazy parameter expressions.
Both exactness checks are independent. Consuming the decoded extent does not
permit consuming the next encoded record. A finalizer can consume or emit a
footer inside `length`; bytes left in the encoded region after finalization
are an error.

Length-preserving transforms can omit `length` when their child consumes a
known amount. A forward-only parent also works for sequential reads. An
unbounded input never grants a transform permission to consume all remaining
data implicitly: requesting all encoded bytes requires a known cursor bound.

Length-changing read adapters must declare
`transform_changes_stream_length!` in their class and the section must supply
an encoded `length`. They can omit `decoded_length` when the child determines
its own extent, such as a counted array or a length-prefixed record. The
adapter is responsible for detecting malformed provider data and any decoded
bytes it buffered but the child did not consume.

`num_bytes` measures the natural encoded output. It applies transform and
output limits, but does not apply the section's declared encoded `length`.
This lets a computed header describe that same section without a circular
length evaluation:

```ruby
class EncodedFile < BinData::Record
  uint32le :encoded_size, :value => lambda { payload.num_bytes }

  section :payload,
    :length => :encoded_size,
    :transform => lambda { MyTransform.new } do
    uint32le :text_size, :value => lambda { text.bytesize }
    string :text, :read_length => :text_size
  end
end
```

`MyTransform` is an application-supplied provider. Normal serialization still
enforces the exact encoded `length`; a size measurement does not waive that
check. Measurements run as separate traversals and inherit active limits.
Factories used during measurement must be able to produce output without
depending recursively on the encoded size being computed.

## Buffering and provider lifecycle

Reads are demand-driven. The child reader asks for decoded bytes as needed;
each request goes through the provider to a bounded view of the encoded
cursor. Short decoded responses are assembled by the child reader. No whole
decoded input is collected by the section adapter.

Writes first serialize the child into a bounded decoded buffer. The section
then calls the transform with chunks of at most 4096 bytes and writes each
encoded result into the parent cursor. This gives compound children a stable
decoded layout and lets their deferred writes complete before encoding.
It also means writes use memory proportional to their bounded decoded extent.
Transform implementations must preserve their format across different write
chunk sizes; retaining an unfinished compression run until the next call or
the finalizer is one example.

The lifecycle is:

1. Evaluate the factory and attach its new transform to the encoded cursor.
2. Call `before_transform` once.
3. Read or write the child representation.
4. Complete automatic deferred work within the decoded domain and check its
   declared extent.
5. Call `after_read_transform` or `after_write_transform` once.
6. Check the encoded extent and detach the transform.

For writes, child serialization completes before step 1. A child validation
failure therefore produces no encoded section bytes. A read/write finalizer
runs only after the child succeeds; it can validate a footer, flush buffered
output, or reject incomplete provider state. An encoded extent mismatch can
still fail after a finalizer has run.

The transform detaches on every exit, including exceptions from
`before_transform`. Reusing a previously attached instance raises
`SchemaError`, even if its earlier operation failed. Provider exceptions
propagate. Failed reads preserve the data object's prior value, while
already-consumed input remains consumed. Buffered `to_binary_s` does not
publish a partial result. An explicitly supplied writer or direct output
stream can contain bytes emitted before a failure.

## Implementing a provider

Subclass `BinData::IO::Transform`. Its default `read` and `write` methods form
an identity transform. Stateful initializers should call `super()`.

```ruby
class ByteXor < BinData::IO::Transform
  def initialize(key)
    super()
    @key = key
  end

  def read(count)
    bytes = chain_read(count)
    return nil if bytes.nil?
    check_decoded_bytes(bytes.bytesize)
    convert(bytes)
  end

  def write(bytes)
    check_encoded_bytes(bytes.bytesize)
    chain_write(convert(bytes))
  end

  private

  def convert(bytes)
    result = create_empty_binary_string
    bytes.each_byte { |byte| result << (byte ^ @key).chr.b }
    result
  end
end
```

The built-in `BinData::Transform::Xor` additionally validates its key. The
allocation checks in this example happen before constructing output; the
section checks returned decoded data again before adopting it.

| Provider method | Contract |
| --- | --- |
| `read(n)` | Return a String of at most `n` decoded bytes, or `nil`/an empty String for clean EOF. A length-preserving adapter must consume the same number of encoded bytes. |
| `write(bytes)` | Transform the supplied decoded String and send encoded output through `chain_write`. The return value is not used. |
| `before_transform` | Initialize provider state or consume/emit a bounded prefix. |
| `after_read_transform` | Validate or finish decoded input and consume a bounded footer. |
| `after_write_transform` | Flush provider state and emit a bounded footer. |
| `chain_read(n)` | Read exactly `n` encoded bytes, or return `nil` only at clean EOF. Partial encoded input raises `TruncatedError`. A missing argument means all remaining bytes only when their bound is known. |
| `chain_write(bytes)` | Write a String inside the encoded region, with checks before the cursor retains it. |
| `chain_offset` | Encoded byte position relative to the section's encoded start. |
| `chain_num_bytes_remaining` | Remaining encoded extent; raises `CapabilityError` when unknown. |
| `chain_seekable?` | Whether the encoded cursor supports bounded seeks. |
| `chain_seek_abs(n)` | Seek to an encoded offset inside the captured region. Writes cannot create a sparse gap through this helper. |
| `chain_skip(n)` | Consume encoded input in bounded chunks, or move within initialized encoded output. |
| `check_decoded_bytes(n)` | Check decoded output and work allowances before constructing `n` bytes. |
| `check_encoded_bytes(n)` | Check encoded output and work allowances before constructing `n` bytes. |

The chain helpers are private provider APIs. Providers receive the controlled
cursor interface rather than the caller's original stream. Declaring a
length change is required for providers with headers, trailers, compression,
or other changes to their byte count. Undeclared length changes raise a
decode or encode error.

## Logical positions, seeking, and delayed fields

Each section starts a decoded address domain at byte zero. Its parent field's
position is the physical encoded position. Child field positions, absolute
offsets, alignment, and delayed offsets refer to the decoded domain. Nested
sections start another decoded domain. The implementation does not invent a
mapping from an arbitrary decoded offset to an encoded file position.

| Input and transform | Child capability |
| --- | --- |
| Bounded seekable input, length-preserving transform | Bounded decoded seeks, remaining-byte counts, and delayed reads. |
| Forward-only input, length-preserving transform | Sequential reads and forward skips; a known bound supplies remaining-byte counts. |
| Length-changing transform | Sequential decoded reads and forward skips; `decoded_length` supplies remaining-byte counts, but does not grant seeking. |

The transform's own `seek_abs`, `skip`, and remaining-size methods reject
length-changing address arithmetic. Forward decoded skips still work through
the child's normal reader, which obtains and discards decoded bytes.

Use `auto_call_delayed_io` on the enclosing operation when section children
contain deferred fields. Automatic jobs complete in the decoded domain before
the transform's finalizer. The output staging buffer supports decoded delayed
writes, including through length-changing providers. Delayed reads require a
bounded seekable decoded reader and therefore fail for forward-only sources
or length-changing transforms.

A delayed read cannot retain a live transform after its section has completed.
Calling `read_now!` after that point raises a cursor error. An outer read
callback runs after the section has completed; it does not extend the
transform's lifetime. Explicit passes must occur during the active child
traversal. All seeks, rereads, padding, and overwrites share operation limits.

Layered seeks also visit their underlying encoded cursors, so they can consume
additional shared seek and transform-work allowances. Successful delayed passes
restore the sequential position. A failing pass attempts restoration, but a
source failure or exhausted allowance in a nested transform can prevent it.
The original error and the prior typed value are preserved; input position is
not transactional. A source whose restoration failed is invalidated for
subsequent use through that retained capability.

## Independent resource limits

All section layers share the enclosing `Context`. Counters are cumulative
across siblings, nested sections, callbacks, rereads, and overwrites.

| Limit | Default | Charge |
| --- | --- | --- |
| `max_transform_encoded_bytes` | 16 MiB | Encoded bytes consumed or emitted across every transform layer. |
| `max_transform_decoded_bytes` | 16 MiB | Decoded bytes returned to children or written into decoded staging buffers. |
| `max_transform_work` | 64 Mi units | Encoded and decoded byte visits plus lifecycle, transform read/write, and chain read/write/seek calls. |
| `max_transform_ratio` | 256 | Maximum output expansion for an individual section. |

On reads, the expansion ratio bounds decoded bytes against encoded bytes
consumed. A declared encoded extent also allows a length-changing request to
be rejected before the provider runs. On writes, it bounds cumulative encoded
output against the staged decoded payload's size. The denominator is at least
one byte, so empty input can carry bounded framing. A zero ratio permits only
zero output. Length-preserving rereads charge all visits without treating the
reread itself as expansion.

`max_bytes` remains a separate shared limit on cursor byte visits. It includes
both the physical encoded cursor and each decoded cursor or staging writer.
For example, reading three bytes through one identity layer uses six bytes of
that budget. Reading four bytes with a two-byte nested identity section uses
ten: four physical bytes, four outer decoded bytes, and two inner decoded
bytes. The transform counters for that nested operation are six encoded and
six decoded bytes. Limits such as `max_depth`, `max_total_elements`,
`max_seeks`, and `max_deferred_tasks` remain shared as well.

`max_output_extent` bounds encoded output. Temporary decoded staging has its
own extent bound from `max_transform_decoded_bytes`, allowing a compressed
payload to decode to more bytes than its encoded output allowance.

These limits bound library-managed reads, buffers, and retained transform
output. A custom provider is trusted Ruby code: it can allocate its own
intermediate objects or loop without calling the adapter. The limits do not
sandbox arbitrary provider code. Providers should use the preflight helpers
before allocation and bound their own internal work.

## Compatibility evidence

`test/sections.rb` covers literal identity/XOR and repetition-pair fixtures,
compound and nested sections, encoded-size prefixes, parameter scopes,
lifecycle failures, transactional values, exact extents, malformed provider
results, expansion limits, shared counters, forward streams, seeking, and
delayed I/O. The same tests run on CRuby and the supported mruby builds.

`tools/upstream_sections.rb` contributes eleven independent common-subset
fixtures to the pinned upstream comparison, including an encoded-length
prefix, nested layers, packed fields, prototypes, and provider hooks. It
compares bytes, snapshots, and sizes against upstream BinData 3.0.1. Local
encoded/decoded bounds, fresh-instance enforcement, resource limits, and
the buffered write contract are explicit extensions to that common API.
