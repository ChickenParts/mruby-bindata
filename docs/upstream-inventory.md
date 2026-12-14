# Upstream compatibility inventory

This is a source audit and a tested subset map, not a claim that arbitrary
BinData schemas run unchanged. The oracle is **BinData 3.0.1**, pinned to
[`055151897d52e94f8b703d91df3cacd0bdeba7a1`](https://github.com/dmendel/bindata/tree/055151897d52e94f8b703d91df3cacd0bdeba7a1).
All upstream source links below use that revision. Issue numbers refer to the
[feature tracker](https://github.com/ChickenParts/mruby-bindata/issues/1).

## Coverage by feature

“Partial” means a useful subset exists and the remaining behavior still needs
implementation or a deliberate compatibility decision. Adding a subset does not
complete the linked issue.

| Area / issue | Current implementation | Remaining upstream surface or difference |
| --- | --- | --- |
| Descriptors, registry, parameters [#2](https://github.com/ChickenParts/mruby-bindata/issues/2) | **Partial:** reusable immutable descriptors; explicit `register`; classes, symbols, descriptors and `[type, options]`; inherited mandatory/optional/default parameters; lazy field/method/parent resolution and array index context | Automatic names and namespace/prefix lookup remain. Unknown options require declarations; Method/UnboundMethod callables and mutually exclusive parameter declarations are outside the current parameter API. [registry][registry], [parameters][params], [lazy evaluation][lazy] |
| Byte integers [#3](https://github.com/ChickenParts/mruby-bindata/issues/3) | **Implemented bounded API; naming differences remain:** every byte width from 8 through 128 has named fields/classes; generic `integer`, `Uint`, `Int`; `:raise`, `:saturate`, `:wrap` | Generic widths are positive multiples of 8, capped at 65,536 bits. Upstream creates named classes for any positive multiple of 8 and clamps; generic `Uint` is a local extension. See normalization timing below. [integers][ints] |
| Bitfields [#4](https://github.com/ChickenParts/mruby-bindata/issues/4) | **Implemented bounded feature scope:** fixed and dynamic signed/unsigned bitfields; both bit orders; packing across fields, arrays and nested records; standalone classes; shared bounded bit cursors | Widths are bounded to 1..65,536. Explicit overflow policies, signed one-bit values and `be` aliases are local extensions. One mixed-order `num_bytes` difference is checked explicitly below. [bits][bits], [local bit contract](bitfields.md) |
| Standalone values/custom primitives [#5](https://github.com/ChickenParts/mruby-bindata/issues/5) | **Partial:** standalone integer/string/bit values; record-backed `Primitive#get/#set`; `BasePrimitive` read/write/default hooks; declared parameters and bounded cursor adapters | Prototype cloning via instance `new`, the complete upstream Base/plugin/initialization API, and custom sizing hooks remain. Current `num_bytes` uses serialization. [base][base], [primitive base][base_primitive], [custom primitive][primitive], [local primitive contract](primitives.md) |
| Arrays [#6](https://github.com/ChickenParts/mruby-bindata/issues/6) | **Partial:** recursive fixed-count arrays with parameterized elements, inline compound blocks, custom primitives, bitfields, choices and per-element index context | Standalone `BinData::Array`, `Uint8Array`, sentinel and EOF modes, growing typed array objects. Count is required and exact on write. [arrays][arrays], [byte arrays][uint8_array] |
| Compound declarations [#7](https://github.com/ChickenParts/mruby-bindata/issues/7) | **Partial:** inherited Record schemas, standalone/inline Struct, named/unnamed fields, inline array/buffer blocks, reusable nested types and mixed explicit endian fields | Upstream `endian :big_and_little` class generation remains. Namespace lookup is tracked with #2. [DSL][dsl], [struct][struct], [local compound contract](compounds.md) |
| Conditional/alternative fields [#8](https://github.com/ChickenParts/mruby-bindata/issues/8) | **Implemented feature scope:** keyed/sparse Choice alternatives, explicit fallback, cached branch state, `copy_on_change`, standalone/reusable choices, `onlyif`, Virtual and hidden fields | Record fields expose selected Ruby values or Records. Choice array elements retain choice objects; snapshots detach their selected values. Choice keys are restricted to Integers, Strings, booleans and `:default`. Field offsets belong to #9/#15. [choice][choice], [struct][struct], [virtual][virtual], [local compound contract](compounds.md) |
| Layout and alignment [#9](https://github.com/ChickenParts/mruby-bindata/issues/9) | **Partial cursor foundation; field DSL missing:** byte/bit cursors align on byte operations, order changes and bounded-region transitions | `byte_align`, Skip length/absolute offset and field layout offsets remain. Cursor alignment alone does not provide the format-level declarations. [alignment][alignment], [skip][skip] |
| Bounded I/O [#10](https://github.com/ChickenParts/mruby-bindata/issues/10) | **Partial:** shared budgets, nested byte regions, bounded seek capability, `buffer`, `rest`, `count_bytes_remaining` record fields, bit cursors and custom primitive adapters | Direct streaming output, upstream Buffer/Rest/CountBytesRemaining standalone classes and wrapper APIs, and transformation integration remain. Exact buffer completion is the local default; overflow is always rejected. [buffer][buffer], [rest][rest], [remaining bytes][remaining], [I/O][io] |
| Random access [#11](https://github.com/ChickenParts/mruby-bindata/issues/11) | **Missing format-level API** | DelayedIO, `read_now!`/`write_now!`, automatic delayed operations and `Skip until_valid`. Cursor seeking alone does not provide these. [delayed I/O][delayed], [skip][skip] |
| Sections/transforms [#12](https://github.com/ChickenParts/mruby-bindata/issues/12) | **Missing** | Section transform factories and the `IO::Transform` lifecycle. [section][section], [I/O][io] |
| Floating point [#13](https://github.com/ChickenParts/mruby-bindata/issues/13) | **Missing** | `FloatLe`/`FloatBe` (32 bits), `DoubleLe`/`DoubleBe` (64 bits), special-value and build capability contract. [floats][floats] |
| Strings/assertions [#14](https://github.com/ChickenParts/mruby-bindata/issues/14) | **Partial with deliberate differences:** exact binary strings, required NUL terminators, initial/computed values, assertions | Padding/trimming/truncation options, `asserted_value`, upstream callable assertion semantics; see the compatibility contract. [strings][strings], [Stringz][stringz], [primitive base][base_primitive] |
| Inspection/tracing [#15](https://github.com/ChickenParts/mruby-bindata/issues/15) | **Partial:** detached snapshots, schema descriptors, parent/index context and encoded byte size | Typed record-field objects, debug names, field offsets, complete reflection and trace APIs. Named scalar record getters return ordinary Ruby values. [base][base], [struct][struct], [trace][trace] |
| Transform adapters [#16](https://github.com/ChickenParts/mruby-bindata/issues/16) | **Missing** | Upstream Zlib, Zstd, LZ4, Lzma, XZ, Brotli and Xor adapters. [transform directory][transforms] |
| Inventory/differential suite [#17](https://github.com/ChickenParts/mruby-bindata/issues/17) | **Partial:** this map and separate-process differential fixtures for the implemented common subset | Feature-by-feature malformed-input, layout, state-transition and oracle coverage remains necessary as the preceding areas are added. |
| C record generation [#18](https://github.com/ChickenParts/mruby-bindata/issues/18) | **Missing** | Project extension, not upstream BinData parity. Existing portable C integer/cursor helpers do not constitute a schema-to-C generator. |

Performance [#20](https://github.com/ChickenParts/mruby-bindata/issues/20), small
builds [#21](https://github.com/ChickenParts/mruby-bindata/issues/21), and API
stabilization [#22](https://github.com/ChickenParts/mruby-bindata/issues/22) remain
separate validation and release work. `num_bytes` currently serializes into a
bounded temporary buffer.

## Integer normalization and constructor semantics

Upstream generated integers clamp in both `assign` and byte encoding. The
initial/computed-value plugins can bypass assignment, which makes the timing
observable. These results were checked with `Uint24le`; its maximum is
16,777,215. [Integer implementation][ints] and [value plugins][base_primitive].

| Operation | Upstream snapshot | Upstream wire bytes |
| --- | ---: | --- |
| `Uint24le.new(16_777_216)` | 16,777,215 immediately | `ff ff ff` |
| `assign(-1)` | 0 immediately | `00 00 00` |
| `new(initial_value: 16_777_216)` | 16,777,216, including after serialization | `ff ff ff` |
| `new(value: 16_777_216)` or a proc returning it | 16,777,216 | `ff ff ff` |

Here, overflow defaults to `:raise`. Selecting `:saturate` matches upstream's
explicit assignment clamping, but also normalizes default/computed values when
they are obtained. `:wrap` takes the value modulo the width and then interprets
the sign bit for signed types; it is an explicit local policy with no upstream
integer-option equivalent. Byte codecs use integers throughout, with no Float
conversion.

Upstream constructor arguments are an optional value, an optional parameter
Hash, and an optional parent data object, in that order. `new(nil)` and
`new(false)` skip assignment because Base checks the value's truthiness. Local
scalar constructors accept a value and optional options Hash, or an options
Hash alone, with optional parent binding; invalid nil/false integer values are
rejected. An explicit value
takes precedence over `initial_value` until `clear`. Upstream computed values
ignore assignment; local computed values reject it. Record construction is
hash assignment, not one positional argument per field. [Base arguments][base]
and [primitive value plugins][base_primitive].

Upstream `Uint24le` exists, while unsuffixed `Uint24` does not; the DSL resolves
unsuffixed integer fields using its endian setting. Upstream `Int` is an
internal class factory module, not the generic standalone class added here.
Upstream also ignores an `endian:` option conflicting with a named `le`/`be`
class; this implementation rejects a conflicting option. [Integer factory][ints].

## Registry and parameter boundaries

Upstream automatically registers underscored class names, preserves namespace
information, searches built-in types first and supports namespace/prefix search
options. Re-registering a different class at the same name warns and replaces
the registration. Local registration is explicit and rejects a conflicting
registration or replacement of a built-in. [Registry][registry] and [Base][base].

Upstream mandatory, optional, default and mutually exclusive parameter sets
are inherited as independent collections. Unknown parameter keys can supply
application-defined values; explicitly nil parameter values are rejected by
sanitization. A lazy symbol or callable resolves in the containing data object's
parameters before its methods, can continue through parent containers, and has
array index context. The source recognizes Proc, Method and UnboundMethod.
[Parameters][params], [sanitization][sanitize] and [lazy evaluator][lazy].

Locally, `mandatory_parameter`, `optional_parameter`, `default_parameter` and
their plural forms are inherited by records and scalar/custom types. Symbols
resolve declared parameters, accessible fields or helper methods, then parent
scopes. Array element expressions have a zero-based `index`. A supplied
parameter expression on a bound child evaluates in its containing scope;
declared defaults evaluate in the child scope. Missing mandatory parameters,
unresolved references and evaluation cycles fail explicitly, and schema
declarations lock once used.

This does not reproduce every upstream parameter rule. Custom option names
must be declared, only Proc expressions are called automatically, and the
mutually exclusive parameter declaration API remains absent. Nil is not
rejected globally: the descriptor or custom codec validates the value required
by its parameter. Automatic class-name registration and namespace/prefix
search remain unfinished.

## Bit packing and compound state

Fixed and dynamic bitfields share the enclosing bounded cursor. Adjacent
fields, arrays and nested records can continue a partial byte; byte operations,
changes of bit order and region boundaries align the cursor. The default bit
order is big and is independent of a record's byte endian. Final output padding
is zero. Local limits and overflow policies apply to every bit operation.
See the [bitfield contract](bitfields.md) and upstream [bit types][bits] and
[I/O implementation][io].

Inline structs, standalone Struct schemas and array/buffer declaration blocks
use the same immutable descriptors as named records. Explicit `be`/`le` fields
can be mixed within one schema; automatic `big_and_little` class generation is
still pending. Choice alternatives may be scalar, custom or compound types.
Changing the discriminator selects an independent cached branch by default;
`copy_on_change` instead copies the active value through the destination type's
normalization rules. Unknown selections require an explicit `:default` branch.
Distinct unknown keys retain distinct cached values even when they share that
fallback type. [DSL][dsl], [Struct][struct] and [Choice][choice].

Virtual fields occupy zero wire bytes. Conditional fields are excluded from
read/write/size/snapshot operations when `onlyif` is false. Hidden and unnamed
fields retain their wire representation but are omitted from snapshots.
Named fields remain accessible when hidden. Local scalar field access returns
the selected Ruby value; an array-held choice retains a small choice object so
branch state survives selection changes. Snapshot values are detached.
See the [compound contract](compounds.md), upstream [Struct][struct] and
[Virtual][virtual].

## Array behavior that needs an explicit policy

Upstream accepts an element type as `[type, parameters]`, including nested arrays
and strings. With neither `initial_length` nor `read_until`, it starts empty.
`initial_length` governs initialization and reads, but assignment can change the
count and indexed access can grow the array. This implementation requires a
count and checks that encoded elements match it. [Arrays][arrays].

Upstream sentinel conditions run after reading and appending the current
element, so the matching element is included. Their evaluator exposes `index`,
`element` and `array`. EOF mode rescues both EOFError and IOError and discards
the incomplete last element; it does not rewind its consumed bytes. For example,
reading uint16le elements from `01 00 02` returns `[1]` and consumes all three
bytes. That observation is not a promise for the future local EOF policy.
`Uint8Array` is a separate optimized value type, not simply the general Array
implementation. [Arrays][arrays] and [Uint8Array][uint8_array].

## Bounded I/O differences

Upstream Buffer pads short writes and truncates long child output to its declared
length. It consumes unused input bytes after reading its child, but does not
necessarily reject physically missing padding: a length-5 uint8 buffer can read
successfully from the single byte `41`. Its `raw_num_bytes` reports the child
size while `num_bytes` reports the declared region size. [Buffer][buffer].

Local `buffer` defaults to `exact: true`: its child must consume or emit the
entire declared region. `exact: false` consumes unused input or pads output with
NUL bytes, while still rejecting a truncated underlying input and child
overflow. Budgets are shared by nested regions; they are not reset for each
buffer. The cursor contract is intentionally stricter than upstream's Buffer
transform behavior. Local bounded cursors permit seeking to the one-past-end
position; upstream Buffer's `seek_abs` rejects its end offset. Seeking is still
limited to the active region and counted against the shared seek budget.

Upstream Rest reads all remaining source bytes. CountBytesRemaining consumes
nothing, writes no bytes, and reports the available count without moving the
source; unknown-size sources can raise IOError. A Buffer can report its declared
remainder even when the underlying stream cannot report a size. Locally, `rest`
and `count_bytes_remaining` require a bounded reader; unknown-length streams
raise `CapabilityError` instead of being read to an unbounded EOF. [Rest][rest],
[remaining bytes][remaining] and [Buffer][buffer].

## Differential evidence and limits

Run the oracle in a separate CRuby process so the two `BinData` namespaces never
share a VM:

```sh
gem install bindata -v 3.0.1
ruby tools/upstream_differential.rb
```

Alternatively, point `BINDATA_UPSTREAM_LIB` at the pinned checkout's `lib`
directory. The runner checks the upstream version in either mode; when using a
source checkout, the caller is responsible for checking its commit. The script
never loads the upstream implementation into mruby.

The current **296 differential cases** combine the existing byte-integer,
string, record and lifecycle fixtures with `tools/upstream_features.rb`.
The expanded set covers signed/unsigned bit widths through selected 257-bit
cases, both bit orders, cross-byte and dynamic packing, inline mixed-endian
structs, choice alternatives and copying, conditional/hidden/virtual fields,
and record-backed and low-level custom primitives. Assigned snapshots, wire
bytes, decoded snapshots and encoded sizes are compared in separate processes.
Wire fixtures use explicit byte patterns or an independent bit-string oracle;
they are not generated by either serializer.

One size difference is expected and checked exactly:

| Fixture | Wire bytes from both implementations | Local `num_bytes` | Upstream `num_bytes` |
| --- | --- | ---: | ---: |
| `bits-order-switch` | `a0 15 aa a3` | 4 | 3 |

The local result reports the actual four emitted bytes. The runner verifies
both size values and still compares the fixture's wire bytes and snapshots;
it does not ignore arbitrary size discrepancies. Other compared results must
match. This is a tested difference from the pinned oracle's mixed bit-order
size calculation, not evidence that every upstream size path differs.

The shared local suites additionally exercise strict and wrapping overflow,
custom parameter scopes, branch cache transitions, truncation and resource
limits on CRuby and mruby. The differential cases do not establish compatibility
for unimplemented features, every possible integer width, all constructors, or
all malformed upstream inputs. Deliberate local rejection rules remain local
tests rather than expected equality with the oracle.

[ints]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/int.rb
[registry]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/registry.rb
[params]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/params.rb
[sanitize]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/sanitize.rb
[lazy]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/lazy.rb
[base]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/base.rb
[base_primitive]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/base_primitive.rb
[primitive]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/primitive.rb
[arrays]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/array.rb
[uint8_array]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/uint8_array.rb
[bits]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/bits.rb
[floats]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/float.rb
[strings]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/string.rb
[stringz]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/stringz.rb
[dsl]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/dsl.rb
[struct]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/struct.rb
[choice]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/choice.rb
[virtual]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/virtual.rb
[alignment]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/alignment.rb
[skip]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/skip.rb
[buffer]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/buffer.rb
[rest]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/rest.rb
[remaining]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/count_bytes_remaining.rb
[io]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/io.rb
[delayed]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/delayed_io.rb
[section]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/section.rb
[trace]: https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/trace.rb
[transforms]: https://github.com/dmendel/bindata/tree/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/transform
