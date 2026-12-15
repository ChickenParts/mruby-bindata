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
| Descriptors, registry, parameters [#2](https://github.com/ChickenParts/mruby-bindata/issues/2) | **Implemented bounded feature scope:** immutable descriptors, class/prototype types, automatic underscored names, namespace/prefix lookup, inherited mandatory/optional/default/exclusive parameters, Proc/Method/UnboundMethod evaluation and parent/index scopes | Unknown options require declarations. Normalized collisions and ambiguous prefix matches fail explicitly; unbound methods use the nearest compatible scope. [registry][registry], [parameters][params], [lazy evaluation][lazy], [local contract](registry_and_parameters.md) |
| Byte integers [#3](https://github.com/ChickenParts/mruby-bindata/issues/3) | **Implemented bounded API; naming differences remain:** every byte width from 8 through 128 has named fields/classes; generic `integer`, `Uint`, `Int`; `:raise`, `:saturate`, `:wrap` | Generic widths are positive multiples of 8, capped at 65,536 bits. Upstream creates named classes for any positive multiple of 8 and clamps; generic `Uint` is a local extension. See normalization timing below. [integers][ints] |
| Bitfields [#4](https://github.com/ChickenParts/mruby-bindata/issues/4) | **Implemented bounded feature scope:** fixed and dynamic signed/unsigned bitfields; both bit orders; packing across fields, arrays and nested records; standalone classes; shared bounded bit cursors | Widths are bounded to 1..65,536. Explicit overflow policies, signed one-bit values and `be` aliases are local extensions. One mixed-order `num_bytes` difference is checked explicitly below. [bits][bits], [local bit contract](bitfields.md) |
| Standalone values/custom primitives [#5](https://github.com/ChickenParts/mruby-bindata/issues/5) | **Implemented feature scope:** standalone values/wrappers, Primitive get/set, BasePrimitive read/write/default hooks, shared/per-instance initialization, prototype `new`, Base helpers and custom sizing | Upstream plugin/argument-processor internals are replaced by descriptors. Ordinary scalar record fields retain Ruby values. Floats follow #13; complete reflection follows #15. [base][base], [primitive base][base_primitive], [custom primitive][primitive], [local lifecycle](primitives.md) |
| Arrays [#6](https://github.com/ChickenParts/mruby-bindata/issues/6) | **Implemented bounded feature scope:** recursive read modes, standalone Array/Uint8Array, indexed/slice assignment, insertion/removal/iteration/resizing and count-taking pop/shift, with cached compounds and parent/index scopes | Fixed writes are strict unless explicitly relaxed; EOF partial elements fail; sentinel writes validate termination; byte fields expose a compact proxy. General typed-array slicing is an additional local API. [arrays][arrays], [byte arrays][uint8_array], [local modes](arrays.md), [collections](array-values.md) |
| Compound declarations [#7](https://github.com/ChickenParts/mruby-bindata/issues/7) | **Implemented feature scope:** inherited Record schemas, standalone/inline Struct, named/unnamed fields, nested blocks, reusable types, mixed explicit endian fields and generated big_and_little variants | Abstract templates require an endian for construction; variants lock independent schemas and use the shared registry. [DSL][dsl], [struct][struct], [local compound contract](compounds.md), [variants](registry_and_parameters.md) |
| Conditional/alternative fields [#8](https://github.com/ChickenParts/mruby-bindata/issues/8) | **Implemented feature scope:** keyed/sparse Choice alternatives, explicit fallback, cached branch state, `copy_on_change`, standalone/reusable choices, `onlyif`, Virtual and hidden fields | Record fields expose selected Ruby values or Records. Choice array elements retain choice objects; snapshots detach their selected values. Choice keys are restricted to Integers, Strings, booleans and `:default`. Record-level field offsets are available under #9. [choice][choice], [struct][struct], [virtual][virtual], [local compound contract](compounds.md) |
| Layout and alignment [#9](https://github.com/ChickenParts/mruby-bindata/issues/9) | **Implemented feature scope:** Skip lengths and forward absolute/relative targets, `Align`, field `byte_align`, `ResumeByteAlignment`, fill/verification, and actual record/field byte/bit offsets | Relative targets, configurable padding, `Align`, and record-level position methods are local additions. Padding must exist physically; position snapshots need refreshing after in-place mutation. `Skip until_valid` belongs to #11. [alignment][alignment], [skip][skip], [local layout contract](layout.md) |
| Bounded I/O [#10](https://github.com/ChickenParts/mruby-bindata/issues/10) | **Implemented bounded feature scope:** shared byte/bit regions, short input/output, seekable direct output, buffered output, standalone Buffer/Rest/CountBytesRemaining and custom primitive adapters | Exact buffer completion is the local default; overflow is rejected. Rest and remaining counts require a known bound. Direct output cannot roll back accepted writes. [buffer][buffer], [rest][rest], [remaining bytes][remaining], [local I/O](io.md) |
| Random access [#11](https://github.com/ChickenParts/mruby-bindata/issues/11) | **Implemented bounded feature scope:** DelayedIO, explicit and automatic passes, forward/backward references, overlap/cycle policy, absolute offsets and Skip until_valid/pattern scanning | Delayed reads and scans require bounded seekable input. Explicit passes restore continuation positions; completed operations advance to the furthest payload. [delayed I/O][delayed], [skip][skip], [local delayed contract](delayed-io.md), [scans](scanning.md) |
| Sections/transforms [#12](https://github.com/ChickenParts/mruby-bindata/issues/12) | **Implemented bounded feature scope:** Section fields/values and factories, IO::Transform lifecycle, identity/XOR, nested logical streams, encoded size measurements and encoded/decoded/ratio/work budgets | Length-changing input needs an encoded bound. Decoded writes are staged under limits. External providers follow #16. [section][section], [I/O][io], [local sections](sections.md) |
| Floating point [#13](https://github.com/ChickenParts/mruby-bindata/issues/13) | **Missing** | `FloatLe`/`FloatBe` (32 bits), `DoubleLe`/`DoubleBe` (64 bits), special-value and build capability contract. [floats][floats] |
| Strings/assertions [#14](https://github.com/ChickenParts/mruby-bindata/issues/14) | **Partial with deliberate differences:** exact binary strings, required NUL terminators, initial/computed values, assertions | Padding/trimming/truncation options, `asserted_value`, upstream callable assertion semantics; see the compatibility contract. [strings][strings], [Stringz][stringz], [primitive base][base_primitive] |
| Inspection/tracing [#15](https://github.com/ChickenParts/mruby-bindata/issues/15) | **Partial:** detached snapshots, schema descriptors, parent/index context, actual field positions, measure_layout!, debug names, to_hex/pretty_print and encoded/custom sizes | Complete typed record-field reflection and trace APIs remain. Named scalar getters return ordinary Ruby values; positions are queried through the record. [base][base], [struct][struct], [trace][trace], [local positions](layout.md) |
| Transform adapters [#16](https://github.com/ChickenParts/mruby-bindata/issues/16) | **Partial:** generic lifecycle, identity and XOR | Optional Zlib, Zstd, LZ4, Lzma, XZ and Brotli providers remain. [transform directory][transforms], [local sections](sections.md) |
| Inventory/differential suite [#17](https://github.com/ChickenParts/mruby-bindata/issues/17) | **Partial:** this map and 397 separate-process differential fixtures for the implemented common subset, including arrays and layout | Feature-by-feature malformed-input, state-transition and oracle coverage remains necessary as the preceding areas are added. Deliberate strict rejection policies are checked by local suites. |
| C record generation [#18](https://github.com/ChickenParts/mruby-bindata/issues/18) | **Missing** | Project extension, not upstream BinData parity. Existing portable C integer/cursor helpers do not constitute a schema-to-C generator. |

Performance [#20](https://github.com/ChickenParts/mruby-bindata/issues/20), small
builds [#21](https://github.com/ChickenParts/mruby-bindata/issues/21), and API
stabilization [#22](https://github.com/ChickenParts/mruby-bindata/issues/22) remain
separate validation and release work. `num_bytes` currently serializes into a
bounded temporary buffer unless a custom sizing hook is supplied.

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
Hash alone, with optional parent binding. Constructor nil leaves the default;
false integer input and explicit `assign(nil)` are rejected. An explicit value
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
the registration. Local automatic and explicit registration reject a conflicting
normalized name or replacement of a built-in. Namespace/prefix resolution is
deterministic and reports ambiguity. [Registry][registry] and [Base][base].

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

Custom option names must be declared. Proc, Method and UnboundMethod expressions
and mutually exclusive parameter declarations are implemented. A bound method
retains its receiver; an unbound method binds to the nearest compatible scope.
Nil is not rejected globally: the descriptor or custom codec validates the
value required by its parameter. See [the local registry and parameter
contract](registry_and_parameters.md) for search order and override semantics.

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
can be mixed within one schema; `big_and_little` generates independent Be/Le
variants, including matching inherited variants. Choice alternatives may be scalar, custom or compound types.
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

## Array modes, collections and deliberate policies

Upstream accepts an element type as `[type, parameters]`, including nested arrays
and strings. With neither `initial_length` nor `read_until`, it starts empty.
`initial_length` governs initialization and reads, but assignment can change the
count and indexed access can grow the array. Locally, omitting both modes also
starts and reads empty. An explicit `initial_length` remains strict on output
unless `strict_length: false` is supplied; this opt-in changes output checking,
not the read count. Indexed reads never grow a local collection; explicit
assignment, insertion or resizing can do so under its limits. [Arrays][arrays].

Upstream sentinel conditions run after reading and appending the current
element, so the matching element is included. Their evaluator exposes `index`,
`element` and `array`. EOF mode rescues both EOFError and IOError and discards
the incomplete last element; it does not rewind its consumed bytes. For example,
reading uint16le elements from `01 00 02` returns `[1]` and consumes all three
bytes. Locally, predicate reads also include the matching element, but missing
terminators fail. Clean EOF before the next element succeeds; partial final
elements raise `TruncatedError`, and source errors propagate.
Predicate writes evaluate the same growing prefix and require a match exactly
at the final element. These are deliberate stricter policies. [Arrays][arrays].

Unbounded loops reserve each element before allocation and require forward
bit progress unless a predicate immediately ends the sequence. Buffered bits
are input for an EOF bit array, so a producer's padding cannot be distinguished
from more elements. EOF output ending in a partial byte is therefore rejected.
Use a count or sentinel for shorter meaningful bit sequences, and explicit
byte alignment before a general EOF array when a header's residual bits are
padding. Unknown-length EOF reads use one byte of bounded lookahead; an
explicit bound avoids the final probe's one-byte budget headroom.
See the [local array mode contract](arrays.md).

`Uint8Array` is a separate optimized value type in both implementations.
Upstream uses an ordinary Ruby Array and `pack`/`unpack`. The local version
stores a binary String and exposes a mutable `ByteArrayValue` proxy; snapshots
and exported byte strings detach their data. Local byte arrays support fixed
or EOF reads, strict counts with an explicit resizing opt-in, and explicit
overflow policies. A local fixed-length default contains zero bytes, while
upstream's `sensible_default` is an empty array. The specialized byte type
always starts at a whole-byte boundary. [Uint8Array][uint8_array] and
[local collection/storage contract](array-values.md).

Standalone `Array` and `Uint8Array` provide indexed assignment, insertion,
removal, iteration and explicit resizing. General arrays retain existing
Choice caches when collection mutations rebind child indices. Slice assignment
and count-taking `pop`/`shift` check bounds and normalize replacements before
committing mutation. This inventory does not claim the entire Ruby Array or
upstream object API.

## Layout and field positions

Default zero padding for `Skip(length:)`, forward `Skip(to_abs_offset:)`,
field `byte_align`, and `ResumeByteAlignment` are covered by common-subset
fixtures. `Align`, `to_rel_offset`, `pad_byte`, `verify_padding`, and record-level
position queries are local additions. Input padding is consumed under the
same byte budgets and must physically exist, even when a source can seek.
Backward skip targets fail; explicit bounded cursor seeks remain available.
[Skip][skip], [alignment][alignment], and [Struct][struct].

Byte alignment uses the containing record's byte origin. Exact bit positions
remain available for nested records beginning partway through a byte. Root
absolute positions are relative to the source position at cursor construction,
not a file-global address. `abs_offset`, `rel_offset`, `field_offset`, and
`field_bit_offset` describe actual traversal, including alignment and
conditional fields. They are queried through the containing Record because
ordinary scalar getters remain Ruby values. After in-place mutations, serialize
or call `measure_layout!` to refresh stored positions. See [layout](layout.md).

This implements the scope of #9. Bounded `Skip until_valid`, delayed passes and
transformation sections extend it under the completed #11/#12 feature scopes;
see [scanning](scanning.md), [delayed I/O](delayed-io.md) and [sections](sections.md).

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

The current **397 differential cases** combine the existing byte-integer,
string, record and lifecycle fixtures with `tools/upstream_features.rb` and
`tools/upstream_array_layout.rb`, plus dedicated registry/endian, lifecycle,
delayed I/O, scanning and section helpers.
The expanded set covers signed/unsigned bit widths through selected 257-bit
cases, both bit orders, cross-byte and dynamic packing, inline mixed-endian
structs, choice alternatives and copying, conditional/hidden/virtual fields,
record-backed and low-level custom primitives, predicate/EOF/default-empty
arrays, explicit collection mutations, compact bytes including `0xff`, and
padding/alignment layouts. Assigned snapshots, wire bytes, decoded snapshots
and encoded sizes are compared in separate processes.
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
