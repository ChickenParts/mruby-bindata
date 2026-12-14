# Compatibility contract

This project implements the BinData record style for mruby and CRuby. It has
independent internals and explicitly bounded behavior. It does not implement
all of upstream BinData's classes or arbitrary existing schemas.

## Supported schema vocabulary

* `BinData::Record` subclasses and inherited fields.
* `endian :little` or `:big`; multi-byte integers require an explicit order.
* Named signed/unsigned integer fields for every byte width from 8 to 128 bits,
  with `le` / `be` suffixes or a per-field `endian:` option. Generic `integer`
  fields support byte-aligned widths through 65,536 bits.
* `overflow :raise/:wrap/:saturate` defaults and per-integer overrides.
* Fixed/dynamic signed and unsigned bitfields, explicit bit order, and shared
  packing across compound boundaries; standalone bit values.
* Standalone integer, String, and Stringz values; custom `Primitive` get/set
  conversions and `BasePrimitive` default/read/write hooks.
* `string` with exactly one of `length:` and `read_length:`.
* `stringz`, optionally bounded with `max_length:` (including its terminator).
* `record :field, type: SomeRecord` and explicitly registered type names.
* Recursive `array` types with explicit `initial_length` and `[type, parameters]`
  elements, including strings, records, other arrays, and buffers.
* `buffer` with explicit type/length and exact consumption; `rest` and
  `count_bytes_remaining` within known bounds.
* Reusable `BinData.type` descriptors and explicit Record/Scalar registration.
* Mandatory/optional/default parameters, inheritance, parent scopes and array indices.
* Inline and standalone Struct, nested declaration blocks, and unnamed fields.
* Choice selection/default branches, branch caching and `copy_on_change`.
* Conditional `onlyif:`, hidden fields, and zero-wire Virtual values.
* `initial_value:` on fields; `value:` on scalar fields; `assert:` on fields.

Lengths may be nonnegative integers, symbols referring to earlier fields, or
Ruby procs evaluated with the containing object as `self`. Declared parameters
and helper methods also participate in resolution; custom class defaults use
the custom object's scope. See [parameters](parameters.md). Length procs must only reference
fields available at that point during decoding. A forward reference during
decoding fails rather than reading a default value. Schemas and their procs are
trusted application code; resource limits do not sandbox arbitrary Ruby code.

`initial_value:` is evaluated lazily for each record. Mutable defaults are
copied. `value:` is evaluated on access and encoding and cannot be assigned by
the caller. During reading, a computed field first stores the received value so
later lengths can use it; after decoding, that value must match the computation.
Compound computed fields are rejected: use ordinary nested/array fields and a
computed scalar length/count instead. Cyclic values/defaults raise `SchemaError`.

`assert: constant` requires equality; `assert: ->(value) { ... }` must return a
truthy result. Assertions run on reading and writing. Assertions are not automatically rerun after in-place application mutations;
encoding validates them again. Integer array elements are normalized on access
using their declared overflow policy. Nested descriptor assertions and computed
checks are deferred until the containing record has finished decoding.

Field definitions lock at the first instance, or when a subclass first copies
the inherited schema. Subclasses have independent field lists. Field names must
be valid symbols, cannot be duplicated, and cannot replace record methods.
Unsupported options fail at declaration time.

## Deliberate differences from upstream BinData

| Area | This implementation | Upstream behavior relevant to migration |
| --- | --- | --- |
| Scalar getters | Ordinary Integer/String values | Typed field objects with delegated value methods |
| Integer overflow | Strict `:raise` default; explicit `:wrap` and `:saturate` | Primitive integer assignment clamps to its range |
| Lazy/computed integers | Getter, snapshot, and encoded value use one normalized value | Lazy/computed snapshots can remain raw while encoding clamps |
| Standalone nil/false input | Rejected for integer values | Constructor skips assignment and uses the default |
| Computed assignment | Rejected as read-only | Assignment is ignored |
| Fixed strings | Exact declared byte count required for writes | Fixed strings can pad or truncate |
| `read_length` strings | Exact declared byte count required for writes too | The parameter primarily controls reading |
| String terminators | Reject embedded NUL on writing and missing NUL on reading | `stringz` can discard bytes after NUL; a bounded read may replace the last byte with NUL |
| `stringz read_length:` | `SchemaError`; use `string` for length-delimited bytes | `read_length` does not make Stringz a length-delimited binary field |
| Array counts | Encoded count must equal `initial_length` | Assignment can replace the array with a different count |
| Unknown options | Rejected unless declared by the custom type | Upstream also permits undeclared application parameters |
| Nested type names | `record ... type:` or explicit `BinData.register` | Upstream automatically registers underscored class names |
| Strict message read | `read_exact(String)` rejects trailing bytes | Ordinary `.read` permits remaining bytes |
| Buffers | Strict bounds; exact consumption by default; optional padding must exist | Buffer can truncate oversized writes or accept missing unused padding |
| Bit widths | Bounded to 1–65,536; signed one-bit values are supported | Generated signed bit classes require at least two bits |
| Mixed bit-order size | `num_bytes` follows actual emitted bytes | Pinned upstream can undercount when bit order changes mid-record |
| Resource limits | Shared per-operation limits on bytes, elements, depth, and seeks | Not an API-compatible copy of upstream resource behavior |

`snapshot` returns hashes, arrays, and detached strings; nested records are
recursively converted. Named getters return live values, so `record.data << ...`
and `record.items << ...` intentionally modify that record. `assign` accepts a
hash or a record snapshot, but computed fields are read-only; to copy values
between schemas with computed fields, assign the noncomputed inputs.
Hidden and unnamed fields remain on the wire but are omitted from snapshots.
Conditional fields are omitted from both wire data and snapshots when their
condition is false. Choices retain branch state; record getters expose the
selected value, while array-held choices use a small proxy to retain their
cached alternatives. See [compound types](compounds.md).

The same `read`/`read_exact`/`write` semantics apply to class or instance reading
where available. `read` and `write` return the record, `to_binary_s` returns a
binary String, and `num_bytes` returns the encoded size. `num_bytes` currently
encodes into a temporary bounded buffer; it is not an allocation-free size pass.

## Integers and mruby builds

The gem declares `mruby-bigint`, making wide integer ranges exact. For example:

* `uint64`: 0 through 18,446,744,073,709,551,615.
* `int64`: -9,223,372,036,854,775,808 through 9,223,372,036,854,775,807.

No float conversion occurs. Range checking shifts nonnegative magnitudes to
avoid native/bigint boundary comparisons and negative-bigint shift behavior
encountered across the supported mruby builds. The C
binding receives four 16-bit limbs; it never reaches into mruby's bigint layout.
Library validation compares integers exactly and avoids oversized bigint shifts
on older runtimes. These local workarounds do not change Ruby operators in
caller-supplied procs or application code. The standalone C codec uses `uint64_t`
and explicit byte shifts for byte widths
1–8. Wider integers use the shared Ruby path. See [types](types.md) for the
generic width API, schema/work bounds, and overflow normalization rules.

The 0.1 build matrix targets mruby 3.4.0 and 4.1.1, including `MRB_INT32` with
UTF-8 strings enabled, and a CRuby reference path. Smaller builds without bigint
are not supported in 0.1. A future small-build profile must specify a lossless
representation or explicit rejection for values the VM cannot represent.

## Bounds and stream behavior

`max_bytes` counts bytes consumed or emitted by a single operation. `read` may
leave trailing bytes, so a larger input String is not itself a budget violation.
`read_exact` additionally rejects any trailing bytes. `max_array_length` caps each
array; `max_total_elements` is cumulative across all arrays, including nested
ones; `max_depth` counts compound traversal through records, arrays, buffers,
choices and custom primitive hooks.
Cursor regions independently obey the same nesting bound. `max_seeks` caps
position changes. Rereads and overwrites consume the byte budget again.

Lazy default arrays check the active operation's limits before materializing
their elements. Accessing such a default outside a read/encode/snapshot operation
uses the default limits. Explicitly supplied application arrays are copied on
assignment and validated against the selected operation limits when serialized.
They are trusted caller data, not allocations driven by untrusted input bytes.

An instance read is transactional for its fields: a failure leaves its old
values intact. Bytes already consumed from a stream cannot be restored by this
library. Stream I/O is blocking; short reads/writes are completed in loops,
while EOF and writes returning no progress raise errors. The library does not
spin on `EAGAIN`, manage socket readiness, or own transport buffering.

## Remaining feature work

IEEE floating-point fields, alignment/skip directives, sentinel/EOF arrays,
standalone typed arrays, Uint8Array, `big_and_little` class generation, automatic
type naming/namespaces, delayed I/O and transform sections remain unimplemented.
Standalone values and custom primitives cover a subset of upstream's typed
object API; prototype cloning, plugin machinery and custom size overrides are
not claimed. Bounded byte/bit cursors and buffers are implemented; direct
seekable output and the complete upstream advanced I/O DSL remain open.
There is no `Marshal`-style object graph
serializer, C record generator, RPC dispatcher, or implicit serialization of
pointers. Passing unrecognized DSL operations raises an error.

## Evidence and upstream references

The shared behavioral suite runs on both VMs. The separate-process differential
runner compares encoded bytes, decoded snapshots, assigned snapshots and sizes against upstream
BinData 3.0.1 and independently authored byte fixtures. It tests the common
subset; strict differences are tested as local rejection cases.

Relevant upstream implementation references:

* [Integers](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/int.rb)
* [Strings](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/string.rb)
* [NUL-terminated strings](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/stringz.rb)
* [Arrays](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/array.rb)
* [Record DSL](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/dsl.rb)
* [Type registry](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/registry.rb)

The [source inventory](upstream-inventory.md) maps remaining surfaces to tracking
issues. See [types](types.md), [parameters](parameters.md),
[bitfields](bitfields.md), [compounds](compounds.md), [custom primitives](primitives.md)
and [bounded I/O](io.md) for supported API details.
