# mruby-bindata

Binary records for mruby, using a familiar BinData-style Ruby DSL and a small,
portable C codec. The library has no application-specific or transport dependencies.

This is an independent implementation of a **documented subset** of
[BinData](https://github.com/dmendel/bindata). It is not a drop-in replacement
for the entire CRuby gem. Version 0.1.0 implements explicit binary layouts,
strict validation, and bounded parsing. See [compatibility](docs/compatibility.md)
for the exact supported API and deliberate differences.

## Add it to mruby

```ruby
MRuby::Build.new do |conf|
  toolchain :gcc
  conf.gembox 'default'
  conf.gem github: 'ChickenParts/mruby-bindata'
end
```

The gem supplies `BinData` when the VM starts; runtime `require` is unnecessary.
It declares its dependencies on mruby's bigint, metaprogramming, class, string,
and enumerable extensions. Bigint is intentional: wide signed and unsigned
integers must remain exact, including on an `MRB_INT32` build. No floating-point
conversion is used to carry integers.

The Ruby implementation also runs on CRuby for development and compatibility
checks:

```ruby
$LOAD_PATH.unshift('/path/to/mruby-bindata/lib')
require 'bindata'
```

Use a separate Ruby process from upstream BinData; they share the `BinData`
namespace.

## A length-delimited packet

```ruby
class Packet < BinData::Record
  endian :little

  uint32 :opcode
  uint32 :data_len, value: -> { data.bytesize }
  string :data, read_length: :data_len
end

packet = Packet.new(opcode: 2, data: "A\0B")
bytes = packet.to_binary_s

decoded = Packet.read_exact(bytes)
decoded.opcode       # => 2
decoded.data         # => "A\0B"
decoded.snapshot     # => { opcode: 2, data_len: 3, data: "A\0B" }
packet.num_bytes     # => 11
```

String lengths are **byte counts**, including in mruby builds with UTF-8 string
support. `string` preserves embedded NULs. `stringz` is a separate type for
NUL-terminated text.

## Nested records and arrays

```ruby
class Point < BinData::Record
  endian :little
  int32 :x
  int32 :y
end

class Polygon < BinData::Record
  endian :little
  uint16 :count, value: -> { points.length }
  array :points, type: Point, initial_length: :count
end

polygon = Polygon.new(points: [{ x: -20, y: 10 }, { x: 40, y: 30 }])
polygon.points[0].x                    # => -20
Polygon.read_exact(polygon.to_binary_s).snapshot

class PositionedObject < BinData::Record
  uint32le :object_handle
  record :position, type: Point
end
```

Named subclasses are registered automatically using underscored names, so
`point :position` resolves `Point` in the surrounding namespace. Use
`search_namespace` or `search_prefix` for other namespaces, or
`BinData.register(:coordinate, Point)` to create an explicit alias. Conflicting
registrations are rejected. See [type names, parameters, and endian variants](docs/registry_and_parameters.md)
for lookup rules and `endian :big_and_little` templates.

## Wider integers and standalone values

```ruby
class Header < BinData::Record
  endian :little
  overflow :raise
  uint24 :length
  int48 :counter, overflow: :wrap
  integer :identifier, bits: 256, signed: false
end

number = BinData::Uint24le.new(0x1000001, overflow: :wrap)
number.snapshot       # => 1
number.to_binary_s    # => "\x01\x00\x00"
number.assign(-1)
number.snapshot       # => 16777215

large = BinData::Uint.new(1 << 200, bits: 256, endian: :big)
large.num_bytes       # => 32
```

Named integer types cover every byte width from 8 through 128 bits. The generic
`integer` field and standalone `Uint` / `Int` support byte-aligned widths through
65,536 bits. Overflow is explicit: `:raise` is the default; `:wrap` uses modulo
arithmetic; `:saturate` clamps to the representable range. Assignment, lazy
defaults, computed values, and snapshots use the same normalization rules.

Standalone `String`, `Stringz`, `Array`, and `Uint8Array` values are also
available. Ordinary scalar record getters continue to return Ruby values;
compact byte-array fields expose a mutable byte collection. See
[types and values](docs/types.md) and [array values](docs/array-values.md) for
the constructor, descriptor, collection, and overflow contracts.

## Packed bits, structs and choices

```ruby
class Entry < BinData::Record
  bit3 :revision
  bit5 :flags
  uint8 :kind
  choice :payload, selection: :kind do
    uint32le 1
    struct 2 do
      uint16be :width
      uint16be :height
    end
  end
  virtual :enabled, value: -> { (flags & 1) != 0 }
end

entry = Entry.new(revision: 2, flags: 1, kind: 2,
                  payload: {width: 320, height: 200})
entry.to_binary_s  # => "\x41\x02\x01\x40\x00\xc8"
entry.payload.width # => 320
entry.enabled       # => true
```

Signed and unsigned bitfields support fixed or dynamic widths through 65,536
bits, both bit orders, and the same overflow policies as byte integers. Adjacent
bitfields remain packed across nested records and arrays. Byte operations,
order changes, seeks, and region boundaries align to a fresh byte. See
[bitfields](docs/bitfields.md) for the precise padding and cursor rules.

Choices retain a separate value for each selection; `copy_on_change: true`
converts the previous value into the new representation. Inline/standalone
structs, anonymous fields, `onlyif:`, `hide`, and zero-wire `virtual` fields are
covered in [compound types](docs/compounds.md).

## Reusable custom primitives

```ruby
class PascalString < BinData::Primitive
  uint8 :byte_count, value: -> { data.bytesize }
  string :data, read_length: :byte_count

  def get; data; end
  def set(value); self.data = value; end
end

PascalString.new('hello').to_binary_s # => "\x05hello"
```

`Primitive` converts a private record through `get` and `set`.
`BasePrimitive` supplies custom default/read/write hooks for formats such as
variable-length integers. Both work as standalone values, fields, array
elements, and bounded-buffer children. See [custom primitives](docs/primitives.md).

Record and scalar subclasses can declare mandatory, optional and default
parameters. Supplied expressions resolve through their containing object;
class defaults use the custom type's own scope. Array element expressions have
an independent `index`. See [parameter evaluation](docs/parameters.md).

## Recursive arrays and bounded regions

```ruby
class Samples < BinData::Record
  array :rows,
    type: [:array, {type: :uint16le, initial_length: 3}],
    initial_length: 2
end

class Payload < BinData::Record
  uint16le :tag
  count_bytes_remaining :remaining_count
  rest :data
end

class Block < BinData::Record
  uint24le :payload_size
  buffer :payload, type: Payload, length: :payload_size
  uint8 :trailer
end
```

Parameterized array elements can be integers, strings, records, buffers, or
other arrays. `buffer` gives its child an explicit byte boundary: `rest` reads
only that region and cannot consume the following field. Buffers require exact
consumption by default; `exact: false` consumes bounded padding on read and
writes zero padding. Oversized output and physically missing padding are errors.

The [cursor API](docs/io.md) supports known-size input, seekable files,
forward-only streams, nested bounded regions, and shared byte/seek budgets.
EOF arrays can probe an unknown-size stream with bounded lookahead. `rest` on
an unknown-size stream requires a bounded `BinData::Reader`; use the format's
declared length to supply that bound.

## Array read modes and byte collections

```ruby
values = BinData::Array.read("\x01\xff\0trailer",
  type: :uint8, read_until: -> { element == 0 })
values.snapshot # => [1, 255, 0]

payload = BinData::Uint8Array.new([0, 128, 255], read_until: :eof)
payload.to_binary_s # => "\0\x80\xff"
payload[1] = 7
payload.snapshot    # => [0, 7, 255]
```

Arrays support fixed counts, predicate termination, and EOF termination.
Predicates run after each element and expose `element`, `index`, and the
growing `array` prefix; the terminating element is included. Serialization
requires the predicate to match exactly the final element. EOF succeeds only
between complete elements: a partial final record, integer, string, or bitfield
raises `TruncatedError`. Packed EOF output must finish at a byte boundary.

An array without a read mode starts and reads empty, while assigned output may
grow. Explicit `initial_length:` remains exact on write by default;
`strict_length: false` opts into independent output resizing. See
[array read modes](docs/arrays.md) for the termination and budget rules.

Standalone arrays provide indexed assignment, insertion, removal, iteration,
and explicit resizing. `uint8_array` fields and `BinData::Uint8Array` keep their
bytes in compact String storage and expose a mutable `ByteArrayValue` proxy;
snapshots return ordinary detached Ruby Arrays. General array fields retain
ordinary Ruby Arrays. See [array values](docs/array-values.md) for the supported
collection operations, including slice assignment and count-taking
`pop`/`shift`, with typed normalization and retained compound state.

## Padding, alignment and field positions

```ruby
class FileEntry < BinData::Record
  uint8 :kind
  skip length: 2
  uint32le :identifier, byte_align: 4
end

entry = FileEntry.new(kind: 1, identifier: 0x12345678)
entry.to_binary_s # => "\x01\0\0\0\x78\x56\x34\x12"
entry.field_offset(:identifier) # => 4
```

`skip` supports byte lengths and forward absolute or relative targets; `align`
and per-field `byte_align:` use the containing record's byte origin.
`resume_byte_alignment` finishes the current packed byte. Padding can use an
explicit `pad_byte:` and optional `verify_padding: true`; missing input padding
always fails. All padding shares the operation's byte and region bounds.

Records expose `abs_offset`, `rel_offset`, `field_offset`, and
`field_bit_offset` from actual traversal. Use `measure_layout!` or serialize
again to refresh positions after changing values in place. See
[layout and field positions](docs/layout.md) for origins, conditional fields,
standalone layout classes. [Delayed I/O](docs/delayed-io.md) covers offset-based
payloads and [scanning](docs/scanning.md) covers bounded marker searches.

## Current supported features

| Feature | API |
| --- | --- |
| Integers | Named byte widths 8–128, generic byte widths through 65,536 bits; signed/unsigned and LE/BE |
| Overflow | Record defaults and per-field/standalone `:raise`, `:wrap`, `:saturate` |
| Standalone values | Integer/string/bit/array values, compounds, layout, Buffer/Rest/CountBytesRemaining, Section and DelayedIO |
| Bitfields | `bitN`, `sbitN`, `le` / `be`, dynamic `nbits:`, standalone `BitN` / `SbitN` |
| Custom primitives | Record-backed `Primitive#get/#set`; read/write/default/size and initialization hooks; prototype `new` |
| Descriptors | Reusable `BinData.type(type, parameters)` and `field descriptor, :name` |
| Parameters | Mandatory/optional/default/exclusive declarations, inheritance, lazy parent/index scopes and method expressions |
| Type lookup | Automatic names, explicit registration, namespace/prefix search and collision checks |
| Byte order | `endian :little` / `:big`, generated `:big_and_little` variants, or an explicit integer type |
| Binary strings | `string :name, length: n` or `read_length: n/:field/proc` |
| NUL-terminated text | `stringz :name`, optionally `max_length:` including the NUL |
| Nested records | `record :name, type: RecordClass`, automatically named classes, or explicit aliases |
| Structs and choices | Inline/standalone `Struct`, `Choice`, tagged alternatives and `copy_on_change` |
| Conditional and virtual fields | `onlyif:`, `hide`, anonymous declarations, `virtual` |
| Arrays | Fixed counts, callable or `:eof` termination, default-empty mode, recursive elements and contained blocks |
| Byte arrays | Compact `Uint8Array` / `uint8_array`, fixed or EOF reads, mutable collection, slices and count removals |
| Layout | `skip`, `align`, `byte_align:`, `resume_byte_alignment`, optional fill/verification, field offsets |
| Bounded I/O | `buffer`, `rest`, `count_bytes_remaining`, `Reader`/`Writer` regions and bounded seeks |
| Random access | `delayed_io`, explicit/automatic passes, root-relative offsets and bounded scans |
| Transform sections | `section`, `IO::Transform`, identity/XOR, nested logical streams and expansion/work bounds |
| Defaults and computed values | `initial_value:`, `value:` (constant or supported callable) |
| Validation | `assert: expected_value` or `assert: ->(value) { ... }` |
| Reading | `Record.read(bytes_or_stream)`, `Record.read_exact(bytes)`, instance equivalents |
| Writing | `to_binary_s`, buffered `write(stream)`, direct `write_direct(stream)`/`write(writer)`, `num_bytes` |
| Access | Named getters/setters, `[]`/`[]=`, `assign(hash)`, `snapshot` |

Scalar getters return ordinary Ruby values, general arrays return Ruby arrays,
compact byte arrays return `ByteArrayValue`, and nested records return record
instances. Delayed and section fields retain small typed proxies for explicit
passes and encoded sizes. Standalone typed wrappers are opt-in.
Array-held choices retain a small value proxy to preserve their branch state;
record choice getters expose the selected ordinary value or nested Record.
Schemas lock when first instantiated; subclasses inherit a separate field list.

## Bounds and errors

```ruby
packet = Packet.read_exact(bytes,
  max_bytes: 1024 * 1024,
  max_array_length: 4096,
  max_total_elements: 16_384,
  max_depth: 16,
  max_seeks: 1024
)
```

Defaults are 16 MiB of consumed/emitted bytes, 65,536 elements per array,
100,000 array elements in total, 64 levels of compound traversal, and 65,536
seeks. Output extent and scan positions each default to 16 MiB; deferred tasks
default to 4,096. Sections separately bound encoded/decoded bytes (16 MiB each),
transform work (64 MiB units), and expansion ratio (256).
Nested cursor regions also have a 64-level default bound. One budget follows the
whole operation. Incoming lengths and counts are checked before input reads or
input-driven array allocation. Override limits per read/encode operation, using
a trusted schema.

Malformed data raises `BinData::DecodeError` (including `TruncatedError` for
insufficient bytes), invalid output raises `BinData::EncodeError`, and exceeded
budgets raise `BinData::LimitError`. Invalid schemas raise `SchemaError`.
Integer overflow under `:raise` raises `RangeError`; unsuitable Ruby value types raise
`TypeError`. Failed reads preserve the destination record's previous values.
They do not rewind an input stream.

`read` consumes one record and permits trailing bytes, matching common framing
use. `read_exact` accepts a String and rejects trailing bytes. Stream adapters
must implement blocking `read(n)` / `write(bytes)`; short operations are retried,
EOF is checked, and a write that makes no progress is rejected. Nonblocking
socket readiness and frame buffering belong to the application.

## Example: framed records

[examples/packet.rb](examples/packet.rb) demonstrates a standalone binary packet
containing a length-delimited archive entry. It is an illustrative format, not
a specification for an existing protocol. Run it with:

```sh
ruby -Ilib examples/packet.rb
# Or, with this gem compiled into mruby:
mruby examples/packet.rb
```

Use `string` with a byte count for arbitrary payloads, and `stringz` only for
NUL-terminated text. For C interoperability, the standalone cursor API encodes
and decodes explicit widths and byte orders without relying on native structure
layout. Framing, dispatch, and nonblocking transport policy belong to consumers.

## Test

```sh
rake test          # Shared Ruby conformance suite + standalone C tests
rake sanitize      # Standalone C tests with ASan and UBSan
gem install bindata -v 3.0.1
rake differential # Independent wire fixtures vs upstream in a separate VM
```

Alternatively set `BINDATA_UPSTREAM_LIB=/path/to/bindata/lib` for the differential
check without installing the upstream gem. The current suite compares 397
cases, including arrays, layout, registry/endian variants, value lifecycle,
offset-based I/O and transforms. It
checks one documented mixed bit-order size difference while requiring all wire
bytes to match their independent fixtures. The upstream dependency is only for
testing.

From an mruby source checkout:

```sh
MRUBY_CONFIG=/absolute/path/to/mruby-bindata/build_config/ci.rb ruby minirake all test
# Also exercise 32-bit mruby integers and UTF-8 strings in a clean build:
BINDATA_INT32=1 BINDATA_UTF8=1 \
  MRUBY_CONFIG=/absolute/path/to/mruby-bindata/build_config/ci.rb ruby minirake all test
```

CI runs the shared tests on CRuby, mruby 3.4.0, and mruby 4.1.1, with an additional
`MRB_INT32` + UTF-8 build, upstream differential fixtures, and C sanitizers.
`MRB_INT32` exercises the integer representation; it is not a claim of testing
on a physical 32-bit CPU.

## Structure and next steps

* `mrblib/bindata.rb`: schemas and records.
* `mrblib/bindata_types.rb`, `bindata_values.rb`: shared descriptors and standalone values.
* `mrblib/bindata_context.rb`: inherited parameters and parent/index evaluation.
* `mrblib/bindata_codec.rb`, `bindata_io.rb`: integer codecs, budgets, and bounded cursors.
* `mrblib/bindata_x_bits.rb`, `bindata_y_compounds.rb`, `bindata_z_primitives.rb`:
  packed bits, compound declarations, and custom primitive hooks.
* `mrblib/bindata_za_array_values.rb`, `bindata_zb_layout.rb`: standalone array
  collections, compact bytes, padding and alignment declarations.
* `mrblib/bindata_zc_positions.rb`, `bindata_zc_streams.rb`, `bindata_zc_values.rb`:
  retained position capabilities, direct output and public value lifecycle.
* `mrblib/bindata_zd_sections.rb`, `bindata_ze_delayed.rb`: bounded transforms
  and explicit/automatic delayed I/O.
* `src/codec.c`, `include/mruby-bindata/codec.h`: standalone C99 codecs with
  bounded cursors, explicit byte order, and sticky errors.
* `src/mruby_bindata.c`: mruby binding using 16-bit limbs, independent of
  mruby's internal bigint representation.
* `test/`: shared behavior tests and independent binary fixtures.
* `docs/`: compatibility contract, validation, and development roadmap.

The C cursor API is usable without a Ruby VM. The DSL currently executes in Ruby;
it does not compile entire records into native descriptors. The P0 feature
scope is implemented. Floating point, additional string/assertion options,
reflection/tracing, optional compression providers and C record generation
remain tracked in [the roadmap](docs/roadmap.md). See
[compatibility](docs/compatibility.md) for the supported API and deliberate
differences from upstream's object model.

MIT licensed. The API is inspired by [dmendel/bindata](https://github.com/dmendel/bindata);
this implementation is maintained independently by ChickenParts.
