# Byte padding, alignment, and field positions

Use layout directives to describe reserved bytes and alignment that belong to a
format. They share the same cursor, region boundaries, and operation budgets as
ordinary fields. Padding is explicitly represented in the schema; it does not
become part of a neighboring value.

```ruby
class Entry < BinData::Record
  uint8 :tag
  skip :length => 2
  uint32le :identifier, :byte_align => 4
  skip :to_rel_offset => 16, :pad_byte => 0xff
  uint8 :flags
end

entry = Entry.new(:tag => 1, :identifier => 0x12345678, :flags => 3)
entry.to_binary_s
# "\x01\0\0\0\x78\x56\x34\x12\xff\xff\xff\xff\xff\xff\xff\xff\x03"
entry.field_offset(:identifier) # 4
entry.field_offset(:flags)      # 16
```

## Skip and explicit alignment

| Declaration | Effect |
| --- | --- |
| `skip :length => n` | Consume or emit exactly `n` padding bytes. |
| `skip :to_rel_offset => n` | Advance to byte `n` relative to the containing record's byte origin. |
| `skip :to_abs_offset => n` | Advance to byte `n` relative to the root cursor's origin. |
| `align :boundary => n` | Advance to the next multiple of `n` bytes relative to the containing record's byte origin. |
| `resume_byte_alignment` | Finish the current partial byte without adding whole padding bytes. |
| `uint16le :value, :byte_align => n` | Apply the same relative alignment immediately before an included field. |

`Skip` requires exactly one of `length`, `to_rel_offset`, `to_abs_offset`,
`until_valid`, or `pattern`. The scanning modes are described in
[scanning](scanning.md); the length and offset modes use the rules below.
Lengths and targets must be nonnegative integers. Boundaries must be positive
integers; boundaries such as 3 or 6 are valid. All accept a literal Integer, a
Symbol resolved through the parameter context, or a supported callable using
the [parameter binding rules](registry_and_parameters.md). A Symbol naming a
field must name an earlier field. Negative sizes,
fractional sizes, unknown options, and conflicting targets are errors.

An offset target equal to the current byte position adds no whole bytes. A
target behind the current position raises `DecodeError` or `EncodeError`; skip
does not seek backwards. To manipulate a bounded cursor explicitly, use its
seeking API described in [io.md](io.md).

Unnamed directives are omitted from the record snapshot. Named `skip` and
`align` fields have an empty String value; their input padding is not retained.
A named `resume_byte_alignment` field has a `nil` value. These directives reject
`initial_value` and `value` options because their serialized behavior is fully
specified by the layout parameters. They support the ordinary `onlyif` and
`hide` field options.

`Skip`, `Align`, and `ResumeByteAlignment` are also standalone scalar classes:

```ruby
padding = BinData::Skip.new(:length => 3, :pad_byte => 0xa5)
padding.to_binary_s # "\xa5\xa5\xa5"
padding.snapshot    # ""

BinData::Skip.read(reader, :to_abs_offset => 16)
BinData::ResumeByteAlignment.read(reader)
```

A standalone operation establishes its own logical origin at the cursor's
current position. `to_rel_offset` is relative to that origin, while
`to_abs_offset` still uses the root cursor's origin. Thus a standalone
`Align.new(:boundary => 4).to_binary_s` produces an empty String: it is already
at relative offset zero. Standalone layout classes can declare and inherit
parameters in the same way as other scalar classes.

## Fill and validation policy

Padding writes zero bytes by default. `pad_byte` changes the written byte and
accepts an Integer in `0..255`, a Symbol, or a Proc. It is independent of the
format's integer byte order and works with bytes above `0x7f` on UTF-8-enabled
mruby builds.

Reading consumes padding without checking its contents by default. Set
`verify_padding: true` to require every padding byte to equal `pad_byte`:

```ruby
class AlignedValue < BinData::Record
  uint8 :tag
  uint16be :number,
    :byte_align => 4,
    :pad_byte => 0xff,
    :verify_padding => true
end

# The three bytes between tag and number must each be 0xff.
AlignedValue.read_exact("\x01\xff\xff\xff\x12\x34".b)
```

`verify_padding` must be literal `true` or `false`. `pad_byte` and
`verify_padding` apply to `Skip`, `Align`, or a field that declares
`byte_align`. Supplying them to an ordinary field without `byte_align` raises
`SchemaError`; the options are never silently discarded. A dynamic fill value
is validated even when input verification is disabled.

Padding must exist on input, including on seekable streams. A missing padding
byte raises `TruncatedError`; a mismatching byte raises `DecodeError` when
verification is enabled. On output, padding is emitted in chunks no larger
than 4,096 bytes. Verified input uses the same bounded chunk size; unverified
input uses the cursor's bounded `skip` operation.

The entire padding request is checked against the active region and remaining
`max_bytes` budget before changing the cursor's alignment or issuing I/O. This
prevents an oversized pad from partly filling a writer before its size limit
is detected. The bytes actually consumed or emitted count against the shared
operation budget. A physical stream can still end or fail after returning some
bytes; cursor I/O is not transactional. Failed record reads preserve the
record's previous values.

## Record-relative alignment and bitfields

`byte_align` and `align` use the **containing record's origin**, including for a
record nested inside a larger record, an array, or a buffer region. They do not
align the root stream's address. For a child beginning at absolute byte 1, a
field at relative aligned offset 4 begins at absolute byte 5.

An excluded `onlyif` field adds no padding. An included field's alignment runs
before its own read or write, so its recorded position points to its value
after the padding. Ordinary byte primitives already finish a partial bit byte
before accessing their bytes. Explicit `resume_byte_alignment`, zero-length
`skip`, and an alignment requiring zero whole padding bytes also finish that
partial byte. On read, unused bits are discarded. On write, unused bits remain
zero; `pad_byte` controls only additional whole bytes.

```ruby
class BitGroups < BinData::Record
  bit3 :first
  resume_byte_alignment
  bit3 :second
end

BitGroups.new(:first => 5, :second => 3).to_binary_s # "\xa0\x60"
```

Nested records can begin partway through an existing byte because nested
records continue the enclosing bit stream. In that case, their **byte origin
is the byte containing their first bit**. Relative byte alignment uses that
whole byte origin, while relative bit offsets use the exact starting bit. For
example, a record beginning at absolute bit 3 and aligning a later field to a
2-byte boundary places that field at absolute bit 16, relative bit 13, and
relative byte 2. This rule avoids treating a byte alignment boundary as a
fractional byte.

## Querying actual field positions

| Method | Meaning |
| --- | --- |
| `record.abs_offset` | The record's starting byte relative to the root cursor's origin, rounded down. |
| `record.rel_offset` | The record's starting byte relative to its containing record's byte origin. |
| `record.field_offset(:name)` | A named field's starting byte relative to the record's byte origin. |
| `record.field_bit_offset(:name)` | A named field's exact starting bit relative to the record's exact starting bit. |
| `record.field_offset(:name, :absolute => true)` | A named field's starting byte relative to the root cursor's origin. |
| `record.field_bit_offset(:name, :absolute => true)` | A named field's exact starting bit relative to the root cursor's origin. |
| `record.measure_layout!(limits = {})` | Refresh field positions by measuring the current values under the supplied operation limits. |

Positions reflect actual traversal, including implicit byte alignment,
explicit padding, conditional fields, and changes in bit order. They are not
estimates obtained by summing each child's standalone size. Compound fields
retain the position where their traversal starts. Ordinary scalar getters keep
returning Ruby values; query their positions through the containing record.
Custom primitives use their first byte or bit access as the public field's
position, including primitives implemented with private record fields.

After a successful read or write, positions describe that operation. Initial
queries can measure an unwritten record. After changing an array or string in
place, call `measure_layout!` or serialize the record to refresh the positions.
An excluded field has no position. During an active traversal, a position
query can refer only to fields already reached; asking for a future or
unavailable field raises `SchemaError`. This allows later offset parameters to
use the actual positions of earlier fields:

```ruby
class ReservedArea < BinData::Record
  uint8 :marker
  skip :to_rel_offset => lambda { field_offset(:marker) + 16 }
  uint8 :next_value
end
```

Cached positions from an earlier operation do not make a future child available
during a new traversal. Independent child size calculations made during a parent
traversal keep their positions temporary. They may query positions reached
within that calculation, and they preserve the parent's previously reached
positions when the calculation finishes.

The root cursor's origin is the source position at cursor construction. If a
file was already positioned at byte 100, root absolute offset 7 refers to file
byte 107. Nested cursor regions retain that root origin. `cursor.offset` remains
relative to the individual cursor, while `cursor.absolute_offset` uses the
root origin. A partial bit byte is already counted by these byte cursor
positions; `cursor.bit_position` reports the exact consumed bit position.

## Upstream compatibility and remaining scope

The default zero-filled `Skip(length:)`, forward `Skip(to_abs_offset:)`,
field-level `byte_align`, and `ResumeByteAlignment` behavior follow
[upstream BinData 3.0.1's skip implementation](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/skip.rb),
[struct alignment](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/struct.rb),
and [explicit alignment primitive](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/alignment.rb).

`Align`, `to_rel_offset`, configurable byte fill, padding verification, and
record-level field position methods are explicit local additions. The
non-byte-aligned containing-record origin rule is documented above rather than
depending on upstream's fractional size arithmetic. Input padding is always
consumed and verified for physical presence; this is stricter than advancing a
seekable source beyond its physical end.

`Skip(until_valid:)` and literal marker scans use the same bounded cursor and
padding rules; see [scanning](scanning.md). [Delayed I/O](delayed-io.md) adds
explicit/automatic offset passes and [sections](sections.md) add transformed
logical address domains. Their captured bounds and shared budgets also apply
to backward access and repeated passes.
