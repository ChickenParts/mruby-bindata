# mruby-bindata

Binary records for mruby, using a familiar BinData-style Ruby DSL and a small,
portable C codec. BAWK's existing ChickenRPC schemas are the first compatibility target;
the library has no window-system, transport, or RPC dependency.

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
and enumerable extensions. Bigint is intentional: all values of `uint64` and
`int64` must remain exact, including on an `MRB_INT32` build. No floating-point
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

`BinData.register(:point, Point)` optionally enables `point :position` in later
record definitions. Registration is explicit to avoid collisions between
unrelated namespaces.

## Supported in 0.1

| Feature | API |
| --- | --- |
| Integers | `uint8/16/32/64`, `int8/16/32/64`; `le`/`be` suffixes for multi-byte types |
| Byte order | `endian :little` / `:big`, or an explicit integer type |
| Binary strings | `string :name, length: n` or `read_length: n/:field/proc` |
| NUL-terminated text | `stringz :name`, optionally `max_length:` including the NUL |
| Nested records | `record :name, type: RecordClass`, or explicit type registration |
| Arrays | `array :name, type: :uint16/RecordClass, initial_length: n/:field/proc` |
| Defaults and computed values | `initial_value:`, `value:` (constant or Proc) |
| Validation | `assert: expected_value` or `assert: ->(value) { ... }` |
| Reading | `Record.read(bytes_or_stream)`, `Record.read_exact(bytes)`, instance equivalents |
| Writing | `to_binary_s`, `write(stream)`, `num_bytes` |
| Access | Named getters/setters, `[]`/`[]=`, `assign(hash)`, `snapshot` |

Scalar getters return ordinary Ruby values, arrays return Ruby arrays, and
nested records return record instances. There is no per-integer wrapper object.
Schemas lock when first instantiated; subclasses inherit a separate field list.

## Bounds and errors

```ruby
packet = Packet.read_exact(bytes,
  max_bytes: 1024 * 1024,
  max_array_length: 4096,
  max_total_elements: 16_384,
  max_depth: 16
)
```

Defaults are 16 MiB of consumed/emitted bytes, 65,536 elements per array,
100,000 array elements in total, and 64 nested records. One budget follows the
whole operation. Incoming lengths and counts are checked before input reads or
input-driven array allocation. Override limits per read/encode operation, using
a trusted schema.

Malformed data raises `BinData::DecodeError` (including `TruncatedError` for
insufficient bytes), invalid output raises `BinData::EncodeError`, and exceeded
budgets raise `BinData::LimitError`. Invalid schemas raise `SchemaError`.
Integer overflow raises `RangeError`; unsuitable Ruby value types raise
`TypeError`. Failed reads preserve the destination record's previous values.
They do not rewind an input stream.

`read` consumes one record and permits trailing bytes, matching common framing
use. `read_exact` accepts a String and rejects trailing bytes. Stream adapters
must implement blocking `read(n)` / `write(bytes)`; short operations are retried,
EOF is checked, and a write that makes no progress is rejected. Nonblocking
socket readiness and frame buffering belong to the application.

## BAWK

[examples/bawk.rb](examples/bawk.rb) implements the existing client envelope
(`uint32 opcode`, `uint32 data_len`, payload), connect records, window creation,
and an mruby command record. Run it with:

```sh
ruby -Ilib examples/bawk.rb
# Or, with this gem compiled into mruby:
mruby examples/bawk.rb
```

BAWK's original generator maps `:byte_array` to `stringz` with a `read_length`
option. That combination does not describe length-delimited arbitrary bytes in
upstream BinData. The example uses `string` and `bytesize` instead. This is an
explicit protocol migration; see [the BAWK integration notes](docs/bawk.md).

## Test

```sh
rake test          # Shared Ruby conformance suite + standalone C tests
rake sanitize      # Standalone C tests with ASan and UBSan
gem install bindata -v 3.0.1
rake differential # Independent wire fixtures vs upstream in a separate VM
```

Alternatively set `BINDATA_UPSTREAM_LIB=/path/to/bindata/lib` for the differential
check without installing the upstream gem. The upstream dependency is only for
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

* `mrblib/bindata.rb`: schema, validation, records, budgets, stream adapters,
  and the pure Ruby primitive reference implementation.
* `src/codec.c`, `include/mruby-bindata/codec.h`: standalone C99 codecs with
  bounded cursors, explicit byte order, and sticky errors.
* `src/mruby_bindata.c`: mruby binding using 16-bit limbs, independent of
  mruby's internal bigint representation.
* `test/`: shared behavior tests and independent binary fixtures.
* `docs/`: compatibility contract, BAWK migration, and development roadmap.

The C cursor API is usable without a Ruby VM. The DSL currently executes in Ruby;
it does not compile entire records into native descriptors. C record generation,
bitfields, floating point, choices, conditional fields, alignment, and custom
primitive classes are tracked in [the roadmap](docs/roadmap.md).

MIT licensed. The API is inspired by [dmendel/bindata](https://github.com/dmendel/bindata);
this implementation is maintained independently by ChickenParts.
