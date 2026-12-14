# Compatibility contract for 0.1

This project implements the BinData record style for mruby and CRuby. It has
independent internals and explicitly bounded behavior. It does not implement
all of upstream BinData's classes or arbitrary existing schemas.

## Supported schema vocabulary

* `BinData::Record` subclasses and inherited fields.
* `endian :little` or `:big`; multi-byte integers require an explicit order.
* Signed and unsigned 8-, 16-, 32-, and 64-bit integer fields. Multi-byte types
  also accept `le` / `be` suffixes, or a per-field `endian:` option.
* `string` with exactly one of `length:` and `read_length:`.
* `stringz`, optionally bounded with `max_length:` (including its terminator).
* `record :field, type: SomeRecord` and explicitly registered type names.
* `array :field, type: SomeRecord/:integer_type, initial_length: ...`.
* `initial_value:` on fields; `value:` on scalar fields; `assert:` on fields.

Lengths may be nonnegative integers, symbols referring to earlier fields, or
Ruby procs evaluated with the record as `self`. Length procs must only reference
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
truthy result. Assertions run on reading and writing. Getter values themselves
are not automatically revalidated after in-place application mutations; encoding
validates them again.

Field definitions lock at the first instance, or when a subclass first copies
the inherited schema. Subclasses have independent field lists. Field names must
be valid symbols, cannot be duplicated, and cannot replace record methods.
Unsupported options fail at declaration time.

## Deliberate differences from upstream BinData

| Area | This implementation | Upstream behavior relevant to migration |
| --- | --- | --- |
| Scalar getters | Ordinary Integer/String values | Typed field objects with delegated value methods |
| Integer overflow | `RangeError`, no truncation or clamping | Primitive integer assignment clamps to its range |
| Fixed strings | Exact declared byte count required for writes | Fixed strings can pad or truncate |
| `read_length` strings | Exact declared byte count required for writes too | The parameter primarily controls reading |
| String terminators | Reject embedded NUL on writing and missing NUL on reading | `stringz` can discard bytes after NUL; a bounded read may replace the last byte with NUL |
| `stringz read_length:` | `SchemaError`; use `string` for length-delimited bytes | `read_length` does not make Stringz a length-delimited binary field |
| Array counts | Encoded count must equal `initial_length` | Assignment can replace the array with a different count |
| Unknown options | Rejected | Upstream also permits user-defined parameters |
| Nested type names | `record ... type:` or explicit `BinData.register` | Upstream automatically registers underscored class names |
| Strict message read | `read_exact(String)` rejects trailing bytes | Ordinary `.read` permits remaining bytes |
| Resource limits | Shared per-operation limits on bytes, elements, and depth | Not an API-compatible copy of upstream resource behavior |

`snapshot` returns hashes, arrays, and detached strings; nested records are
recursively converted. Named getters return live values, so `record.data << ...`
and `record.items << ...` intentionally modify that record. `assign` accepts a
hash or a record snapshot, but computed fields are read-only; to copy values
between schemas with computed fields, assign the noncomputed inputs.

The same `read`/`read_exact`/`write` semantics apply to class or instance reading
where available. `read` and `write` return the record, `to_binary_s` returns a
binary String, and `num_bytes` returns the encoded size. `num_bytes` currently
encodes into a temporary bounded buffer; it is not an allocation-free size pass.

## Integers and mruby builds

The gem declares `mruby-bigint`, making the complete ranges available:

* `uint64`: 0 through 18,446,744,073,709,551,615.
* `int64`: -9,223,372,036,854,775,808 through 9,223,372,036,854,775,807.

No float conversion occurs. Range checking shifts nonnegative magnitudes to
avoid native/bigint boundary comparisons and negative-bigint shift behavior
encountered across the supported mruby builds. The C
binding receives four 16-bit limbs; it never reaches into mruby's bigint layout.
The standalone C codec uses `uint64_t` and explicit byte shifts.

The 0.1 build matrix targets mruby 3.4.0 and 4.1.1, including `MRB_INT32` with
UTF-8 strings enabled, and a CRuby reference path. Smaller builds without bigint
are not supported in 0.1. A future small-build profile must specify a lossless
representation or explicit rejection for values the VM cannot represent.

## Bounds and stream behavior

`max_bytes` counts bytes consumed or emitted by a single operation. `read` may
leave trailing bytes, so a larger input String is not itself a budget violation.
`read_exact` additionally rejects any trailing bytes. `max_array_length` caps each
array; `max_total_elements` is cumulative across all arrays, including nested
ones; `max_depth` counts the root record and every nested record.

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

## Not implemented in 0.1

Bitfields, IEEE floating-point fields, choices/unions, conditional fields,
alignment/padding directives, arrays of strings or anonymous nested arrays,
custom primitive subclasses, seek/offset/lazy parsing, and upstream's typed
primitive object API are not supported. There is no `Marshal`-style object graph
serializer, C record generator, RPC dispatcher, or implicit serialization of
pointers. Passing unrecognized DSL operations raises an error.

## Evidence and upstream references

The shared behavioral suite runs on both VMs. The separate-process differential
runner compares encoded bytes, decoded snapshots, and sizes against upstream
BinData 3.0.1 and independently authored byte fixtures. It tests the common
subset; strict differences are tested as local rejection cases.

Relevant upstream implementation references:

* [Integers](https://github.com/dmendel/bindata/blob/master/lib/bindata/int.rb)
* [Strings](https://github.com/dmendel/bindata/blob/master/lib/bindata/string.rb)
* [NUL-terminated strings](https://github.com/dmendel/bindata/blob/master/lib/bindata/stringz.rb)
* [Arrays](https://github.com/dmendel/bindata/blob/master/lib/bindata/array.rb)
* [Record DSL](https://github.com/dmendel/bindata/blob/master/lib/bindata/dsl.rb)
* [Type registry](https://github.com/dmendel/bindata/blob/master/lib/bindata/registry.rb)
