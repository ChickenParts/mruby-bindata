# Bounded skip scans

`Skip` can find the next valid binary header while leaving that header available
for the following field. Scans use bounded, seekable input and the same resource
budgets as the rest of the read operation.

Exactly one target is required:

| Option | Meaning |
| --- | --- |
| `length` | Consume the specified number of bytes |
| `to_abs_offset` | Consume bytes up to a forward offset from the root reader origin |
| `to_rel_offset` | Consume bytes up to a forward offset from the containing record origin |
| `until_valid` | Try a type descriptor at successive byte offsets and accept its first successful parse |
| `pattern` | Find the first occurrence of a nonempty literal binary String |

The existing length and offset forms retain their previous behavior. `pattern`
is a local convenience; upstream compatibility uses `until_valid`.

## Validate a candidate header

An `until_valid` value accepts the same type forms as a field: a registered
Symbol, a Record or Scalar class, a prepared descriptor, a configured prototype,
or `[type, options]`.

```ruby
class Container < BinData::Record
  skip until_valid: [:string, {length: 4, assert: 'CHNK'}]
  string :magic, length: 4
  uint16be :identifier
end

object = Container.read_exact("junkCHNK\x12\x34")
object.identifier  # => 0x1234
object.to_binary_s # => "\0\0\0\0CHNK\x12\x34"
```

Use a block when more than one field determines whether a candidate is valid:

```ruby
class VersionedContainer < BinData::Record
  skip do
    string :magic, length: 4, assert: 'CHNK'
    uint8 :version, assert: 1
  end
  string :magic, length: 4
  uint8 :version
end
```

The block becomes a separate inline Struct. Its fields, assertions, computed
values, nested arrays, and parameters follow the ordinary descriptor rules.
Candidate expressions can refer to the containing record through the existing
parent/parameter scope. An explicit `until_valid` option and a block cannot be
combined.

Every candidate finishes its own validation before the scan accepts it. A
surrounding deferred I/O operation cannot postpone a failed candidate's
assertions until the whole record finishes. A candidate containing delayed
fields completes those fields in its own isolated validation pass. Its jobs
and layout results do not join the surrounding operation. All work still uses
the surrounding operation's shared resource counters.

Standalone Skip subclasses can declare their validator directly:

```ruby
class HeaderScan < BinData::Skip
  mandatory_parameter :expected_identifier
  endian :big
  uint16 :identifier, assert: ->(value) { value == expected_identifier }
end

reader = BinData::Reader.new("xx\x12\x34", BinData::Context.new({}))
padding = HeaderScan.read(reader, expected_identifier: 0x1234)
reader.offset       # => 2
reader.read(2)      # => "\x12\x34"
padding.snapshot   # => ""
padding.num_bytes  # => 2
```

Validator declarations inherit and become immutable after use. A subclass can
extend a parent's validator with more fields before it is used. Namespace and
prefix search, byte order, and custom parameter declarations work the same way
as other compound declarations.

## Find a literal pattern

```ruby
class MarkedValue < BinData::Record
  skip :padding, pattern: "\x00\xffMAGIC"
  string :marker, length: 7
  uint8 :value_byte
end
```

Patterns are copied into immutable schema state and compared as bytes. They
may contain NULs or bytes outside ASCII. Overlapping occurrences are handled
by checking successive byte offsets. Empty patterns, regular expressions,
Symbols, and callable patterns are rejected; use a typed validator for a
dynamic condition.

The match is left unconsumed for the next field. Standalone scanning normally
uses an existing Reader so the caller can consume the match afterwards. A
standalone `read_exact` still enforces its ordinary no-trailing-bytes contract.

## Preserved length and serialization

Named Skip getters and snapshots remain empty Strings. Internally, a successful
scan retains only the number of skipped bytes. Serialization writes that many
padding bytes, using zero by default or the configured `pad_byte`. It does not
retain the original skipped input. This matches upstream's ordinary
read-then-write behavior for `until_valid`.

A new scan value writes zero bytes before its first successful scan. `clear`
or assigning an empty String resets the retained length. Copying a materialized
record preserves its scan lengths; reconstructing a record only from its
snapshot cannot recover those lengths because snapshots deliberately contain
only the public empty String values.

`verify_padding: true` additionally verifies the skipped bytes against
`pad_byte` once a match is found. The marker remains outside that padding.
Output padding is still subject to byte and output-extent limits.

## Bounds, budgets, and failure behavior

Scanning requires a Reader with a known extent and bounded seeking. Strings
provide both. File-like sources can provide `read`, `pos`, `seek`, and a known
size; an explicit Reader length can supply the extent when the source cannot.
A bounded child region limits the scan to that region, even if more source
bytes exist after it. Unbounded or nonseekable readers raise `CapabilityError`
before scanning reads any bytes.

Each candidate consumes one unit of `max_scan_bytes`, including the initial
position and an EOF candidate when a typed validator is tried there. Probe
reads and rereads consume `max_bytes`. Outbound and restoration seeks reserve
`max_seeks` together. Layered transforms additionally charge encoded seeks and
transform work; an exhausted nested allowance or a source failure can prevent
restoration and invalidates the retained input capability. The original error
is preserved. Once a match is found, consuming the skipped bytes through
the sequential reader also counts toward `max_bytes`.

For example, scanning `ABABXABABY` for `ABABY` tries six candidates. Before the
caller reads the marker, that scan uses six scan units, 35 bytes of read work,
and 11 reserved seeks. The retained output padding is five bytes.

Array element, nesting depth, transform, and deferred-task limits remain
cumulative across failed candidates. No candidate receives a fresh resource
budget. Multiple scan fields share the same counters as each other and all
other fields in the operation.

A validator's `DecodeError` rejects that candidate and advances the search by
one byte. Schema errors, capability failures, resource-limit failures, and
other callback exceptions propagate. A scan that exhausts the input without a
match raises `DecodeError`. A partial literal prefix at the end, or a typed
candidate truncated while bytes remain, produces `TruncatedError` if no later
candidate succeeds.

Successful probe reads restore both the sequential cursor position and the underlying
source position. A normal unsuccessful scan also leaves that cursor at the scan's
start, while retaining the bytes and work already charged. If restoration itself
fails, further access through that capability raises `CursorError`. Earlier fields in
the same read may already have consumed input. Record and standalone value
reads keep their usual transactional value behavior: a failed scan does not
replace an earlier successfully decoded value or its retained skip length.

The scan tests include independent literal vectors, overlapping patterns,
partial candidates, nonzero stream origins, child bounds, every shared scan
budget, deferred validation isolation, and state restoration after errors.
Separate pinned upstream cases compare the common `until_valid` wire behavior.
