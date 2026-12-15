# Delayed I/O and offset tables

`delayed_io` declares a typed value whose bytes live at an explicit offset.
The sequential pass records a bounded cursor capability and continues through
the header. A later pass reads or writes the value. This supports directory
tables, backward references, payloads after padding, and lengths stored in
footers without opening another file or escaping a containing region.

```ruby
class IndexedData < BinData::Record
  auto_call_delayed_io
  uint16le :data_offset
  uint16le :data_length
  delayed_io :payload, :read_abs_offset => :data_offset do
    string :data, :length => :data_length
  end
end

record = IndexedData.new(:data_offset => 6, :data_length => 3,
                         :payload => 'abc')
record.to_binary_s # => "\x06\0\x03\0\0\0abc"
IndexedData.read_exact(record.to_binary_s).payload.snapshot # => "abc"
```

The child may be a scalar, array, record, choice, buffer or section. A single
inline declaration supplies the child directly; multiple declarations create
an inline Struct. `:type` also accepts the ordinary descriptor/class/parameter
forms. Offset expressions use the enclosing parameter scope. They may refer
to header fields declared after the delayed field, because evaluation waits
for the delayed pass. Missing fields and cyclic dependencies raise errors.

## Explicit and automatic passes

| API | Behavior |
| --- | --- |
| `read_abs_offset:` | Required nonnegative absolute offset or lazy expression. |
| `write_abs_offset:` | Optional output offset expression; otherwise use `read_abs_offset`. |
| `auto_call_delayed_io` | Perform pending passes after the sequential traversal and before validation/exactness checks. Inherited by subclasses. |
| `auto_call_delayed_io false` | Disable automatic passes in a subclass. |
| `field.read_now!` | Read through the retained input capability; repeated calls re-read and spend the same shared budget. |
| `field.write_now!` | Write through the retained output capability; repeated calls overwrite and spend the same budget. |
| `field.abs_offset = n` | Override the target offset for subsequent passes without changing the schema. |
| `field.abs_offset` / `rel_offset` | Report the explicit target/last completed position; DelayedIO follows upstream's absolute-offset convention for both names. |
| `field.snapshot` | Return the detached child value. Without automatic processing, a pending field still has its default until explicitly read. |
| `field.num_bytes` | Measure the child representation, excluding any gap before it. |

An automatic pass processes declarations in encounter order. Newly discovered
jobs in nested values join the same queue. A dependency on another delayed
value resolves that value first; a dependency cycle raises `SchemaError`.
Computed length/offset fields retain their received wire values during delayed
decoding, then undergo the normal computed-value check after the payload exists.

Use a public callback for explicit passes that belong to one operation:

```ruby
value = BinData::DelayedIO.new(:type => :uint16be, :read_abs_offset => 2)
value.read_exact("\0\0\x12\x34") { |item| item.read_now! }
value.snapshot # => 4660
value.to_binary_s { |item| item.write_now! } # => "\0\0\x12\x34"
```

The callback receives the same receiver, with staged decoded fields. A failed
read, callback, automatic pass, assertion or exact-consumption check restores
the receiver's previous library-owned value and field positions. Application
side effects performed by a callback are outside that transaction. For explicit
passes after `read` has returned, the individual delayed value keeps its old
value if its new decode fails.

A successful explicit pass restores the sequential cursor position. At the end of the
public operation, completed passes advance that operation's cursor to the
furthest endpoint they reached. This makes `read_exact` and a subsequent record
read account for payload bytes as well as the header. An explicit pass invoked
after the public operation returns leaves the caller's sequential position
unchanged. These cursor rules are deliberately stricter than upstream's direct
seeking of a shared stream.

## Origins, bounds and overlap

Offsets are relative to the root cursor's initial position. A stream initially
positioned at file byte 100 maps delayed offset 7 to file byte 107. A bounded
buffer retains those root coordinates and additionally restricts the target
and every accessed byte to its own interval. A transformed section starts a
separate logical address domain at zero; its encoded bytes have no general
one-to-one relationship with decoded positions.

Reads require a known bound and usable seek capability. A String provides both.
Forward-only or unknown-size streams raise `CapabilityError`; there is no
implicit unbounded buffering. Use an explicitly bounded Reader when a seekable
source cannot report its size. Retained input capabilities require the source
to remain available and stable. Clearing or cloning a delayed value drops its
old cursor references. Transform-backed capabilities are valid only while the
transform is attached, so delayed work inside a section should complete through
automatic passes before section finalization.

Writes require a seekable buffered or direct Writer. Future targets are reached
by explicitly emitting zero padding in bounded chunks. Sparse OS seeks are not
used. Backward references and overlaps are supported; the last executed write
wins at overlapping bytes. Every overwrite counts again toward `max_bytes`.
Such a schema is responsible for the meaning of its overlaps: serializing one
field can deliberately replace the bytes originally emitted for another.

Ordinary `write(stream)` first prepares a complete bounded binary String.
`write_direct(stream)` and `write(existing_writer)` emit incrementally. A direct
output failure may leave part of the file written; the failed sink cannot be
reused, and the original stream exception is preserved even if restoration also
fails. Field positions remain those of the last successful operation.
Failed reads attempt to restore their source position, but a source error or
an exhausted nested transform seek/work allowance can prevent restoration.
That retained input capability is invalidated; later access raises `CursorError`.
The original failure and prior decoded values are preserved.

## Shared limits

| Limit | Default | Meaning |
| --- | ---: | --- |
| `max_deferred_tasks` | 4,096 | Jobs registered plus repeated explicit executions. Dependency cycles also have an immediate guard. |
| `max_output_extent` | 16 MiB | Greatest output endpoint, independently of total write work. |
| `max_seeks` | 65,536 | Shared repositioning budget, including reservations for restoring a delayed pass. |
| `max_bytes` | 16 MiB | Cumulative reads, writes, rereads, overwrites and emitted gap padding. |

A delayed pass reserves its outward/restoration seek allowance before changing
the underlying position. Reservations may conservatively include a restoration
that becomes unnecessary for an empty operation. The enclosing operation's
final advance spends its own seek allowance. Layered transforms additionally
charge the encoded seeks and transform work they perform. All nested values
keep the same element and depth limits. Each job retains the structural depth
at which it was declared, and active dependency chains also obey `max_depth`.
Starting another pass cannot reset those bounds. A region boundary always
takes precedence over a larger global allowance.

The independent directory and footer fixtures are in
[`test/delayed_io.rb`](../test/delayed_io.rb), with common-subset upstream vectors
in [`tools/upstream_delayed.rb`](../tools/upstream_delayed.rb). Literal-pattern
and validator-based scans are described in [scanning](scanning.md).
