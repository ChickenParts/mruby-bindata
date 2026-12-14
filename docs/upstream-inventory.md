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
| Descriptors, registry, parameters [#2](https://github.com/ChickenParts/mruby-bindata/issues/2) | **Partial:** reusable immutable descriptors; explicit `register`; classes, symbols, descriptors and `[type, options]`; record-context length/value procs | Automatic names and namespace lookup; inherited mandatory/optional/default/custom parameters; parent evaluator and array index context. Unknown options are rejected. [registry][registry], [parameters][params], [lazy evaluation][lazy] |
| Byte integers [#3](https://github.com/ChickenParts/mruby-bindata/issues/3) | **Implemented bounded API; naming differences remain:** every byte width from 8 through 128 has named fields/classes; generic `integer`, `Uint`, `Int`; `:raise`, `:saturate`, `:wrap` | Generic widths are positive multiples of 8, capped at 65,536 bits. Upstream creates named classes for any positive multiple of 8 and clamps; generic `Uint` is a local extension. See normalization timing below. [integers][ints] |
| Bitfields [#4](https://github.com/ChickenParts/mruby-bindata/issues/4) | **Missing** | Fixed `BitN`/`BitNle`/`SbitN`/`SbitNle`, dynamic `Bit`/`BitLe`/`Sbit`/`SbitLe` with `nbits`, packing across field boundaries. [bits][bits] |
| Standalone values/custom primitives [#5](https://github.com/ChickenParts/mruby-bindata/issues/5) | **Partial:** integer, String and Stringz objects with assignment, value, snapshot, clear, sizing and binary I/O | Upstream `BasePrimitive` hooks and record-backed `Primitive#get/#set`; prototype cloning via instance `new`; general delegation and the complete Base API. [base][base], [primitive base][base_primitive], [custom primitive][primitive] |
| Arrays [#6](https://github.com/ChickenParts/mruby-bindata/issues/6) | **Partial:** recursive fixed-count arrays, including parameterized string, array and record elements | Standalone `BinData::Array`, `Uint8Array`, sentinel and EOF modes, growing typed array objects. Count is required and exact on write. [arrays][arrays], [byte arrays][uint8_array] |
| Compound declarations [#7](https://github.com/ChickenParts/mruby-bindata/issues/7) | **Partial:** Record subclasses, inheritance and explicitly typed nested records | Standalone/inline Struct, anonymous fields, inline array-element blocks, `big_and_little` variants. [DSL][dsl], [struct][struct] |
| Conditional/alternative fields [#8](https://github.com/ChickenParts/mruby-bindata/issues/8) | **Missing** | Choice selection/default handling, `onlyif`, Virtual, hidden fields. [choice][choice], [struct][struct], [virtual][virtual] |
| Layout and alignment [#9](https://github.com/ChickenParts/mruby-bindata/issues/9) | **Missing field DSL** | `byte_align`, Skip length/absolute offset, bit alignment and field layout offsets. New byte cursors are a foundation, not these APIs. [alignment][alignment], [skip][skip] |
| Bounded I/O [#10](https://github.com/ChickenParts/mruby-bindata/issues/10) | **Partial:** shared budgets, nested byte regions, bounded seek capability, `buffer`, `rest`, `count_bytes_remaining` record fields | Upstream Buffer/Rest/CountBytesRemaining standalone classes and wrapper APIs; upstream transformation integration. Exact buffer completion is the local default; overflow is always rejected. [buffer][buffer], [rest][rest], [remaining bytes][remaining], [I/O][io] |
| Random access [#11](https://github.com/ChickenParts/mruby-bindata/issues/11) | **Missing format-level API** | DelayedIO, `read_now!`/`write_now!`, automatic delayed operations and `Skip until_valid`. Cursor seeking alone does not provide these. [delayed I/O][delayed], [skip][skip] |
| Sections/transforms [#12](https://github.com/ChickenParts/mruby-bindata/issues/12) | **Missing** | Section transform factories and the `IO::Transform` lifecycle. [section][section], [I/O][io] |
| Floating point [#13](https://github.com/ChickenParts/mruby-bindata/issues/13) | **Missing** | `FloatLe`/`FloatBe` (32 bits), `DoubleLe`/`DoubleBe` (64 bits), special-value and build capability contract. [floats][floats] |
| Strings/assertions [#14](https://github.com/ChickenParts/mruby-bindata/issues/14) | **Partial with deliberate differences:** exact binary strings, required NUL terminators, initial/computed values, assertions | Padding/trimming/truncation options, `asserted_value`, upstream callable assertion semantics; see the compatibility contract. [strings][strings], [Stringz][stringz], [primitive base][base_primitive] |
| Inspection/tracing [#15](https://github.com/ChickenParts/mruby-bindata/issues/15) | **Partial:** snapshots, schema descriptors and encoded byte size | Typed record-field objects, parent/debug names, field offsets, complete reflection and trace APIs. Named record getters return ordinary Ruby values. [base][base], [struct][struct], [trace][trace] |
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
Hash alone; invalid nil/false integer values are rejected. An explicit value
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
The current local evaluator accepts record-context procs and earlier-field
symbols; it does not implement that parent resolution system. [Parameters][params],
[sanitization][sanitize] and [lazy evaluator][lazy].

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

The current **89 differential fixtures** preserve the original 26 common-subset
cases and add named/generic 24-, 40-, 48-, 56- and 128-bit values, both byte
orders, signed extrema, saturating assignments and standalone lifecycle inputs.
They compare assigned snapshots, independently specified wire bytes, decoded
snapshots and encoded sizes. All 89 pass against the pinned oracle. The new
width fixtures were authored from explicit byte patterns and mathematical range
boundaries, not generated by either serializer.

`test/feature_vectors.rb` also exercises local wrapping, strict overflow,
standalone clear/assignment behavior and recursive type parameters on CRuby and
mruby. The fixtures do not establish compatibility for unimplemented features,
every possible integer width, all constructors, or malformed upstream inputs.
Tests for deliberate local rejection rules are kept in the local suite rather
than treated as expected equality with the oracle.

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
