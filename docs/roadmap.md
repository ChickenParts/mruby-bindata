# Roadmap

## 0.1: usable binary records

Implemented in this repository:

* A mrbgem with a CRuby reference path and portable C integer/byte cursors.
* Exact signed/unsigned integer codecs, explicit byte order, binary strings,
  NUL-terminated strings, nested records, and arrays.
* Defaults, computed scalar lengths, assertions, strict input/output validation,
  and cumulative resource budgets.
* Standalone framing/payload examples, independent byte fixtures, upstream differential
  checks, shared mruby/CRuby tests, and native sanitizer tests.

The initial implementation deliberately exposes a manageable subset. A feature
is added when a concrete format needs it and its encoding/decoding semantics
can be tested independently of the implementation.

## First P0 feature batch

Implemented on the reusable descriptor and cursor foundations:

* Byte-aligned integer widths through 65,536 bits, with native codecs for 8–64
  bits and a shared Ruby path for larger widths; explicit overflow policies.
* Standalone integer, binary string, and NUL-terminated string values.
* Parameterized recursive fixed-count arrays, including arrays of strings.
* Bounded buffers, rest bytes, remaining counts, seek-aware readers, and nested
  reader/writer regions with shared budgets.
* An expanded pinned upstream differential suite and an issue-mapped
  [compatibility inventory](upstream-inventory.md).

These complete the integer feature scope in #3 and advance #2, #5, #6, #10,
and #17. The latter issues remain open for their remaining acceptance criteria.

## Second P0 feature batch

Implemented on the shared descriptor and cursor foundations:

* Fixed and dynamic signed/unsigned bitfields from 1 through 65,536 bits,
  both bit orders, standalone classes, cross-field packing and explicit
  alignment at byte operations and bounded-region boundaries.
* Inherited mandatory, optional and default parameter declarations; lazy
  parameter/field/method resolution, parent binding and array element indices.
* Record-backed `Primitive#get/#set` and `BasePrimitive` read/write/default
  hooks, reusable in records, arrays, choices and bounded buffers.
* Inline and standalone Struct, inline array/buffer declaration blocks,
  unnamed fields and mixed explicit endian fields.
* Choice alternatives and explicit fallbacks, independently cached branches,
  `copy_on_change`, reusable/standalone choices, `onlyif`, Virtual and hidden
  fields.
* Expanded upstream coverage through `tools/upstream_features.rb` for
  bitfields, compound declarations and custom codecs. One mixed bit-order
  fixture explicitly checks a size difference: both implementations emit four
  bytes, while upstream reports three and the local implementation reports four.

This implements the bounded feature scope of #4 and the choice/conditional
field scope of #8. It advances #2, #5, #6, #7, #10 and #17 without treating their
remaining upstream APIs as complete. See the
[compatibility inventory](upstream-inventory.md) for supported semantics and
deliberate differences.

## Third P0 feature batch: arrays and layout

Implemented on the existing parameter and cursor APIs:

* Predicate and EOF array reads, default-empty arrays, and predicate scopes
  containing `element`, `index`, and the growing array prefix. Terminators are
  included; writes validate that the final element terminates the sequence.
* Strict partial-element EOF errors, forward bit-progress checks, bounded
  unknown-stream EOF lookahead, and shared element/depth/byte limits. EOF output
  must finish on a complete byte boundary.
* Standalone `BinData::Array` with indexed access, insertion, removal,
  iteration, explicit resizing and cached Choice preservation. Fixed output
  counts remain strict unless `strict_length: false` is requested.
* Compact String-backed `Uint8Array` and `uint8_array` fields, mutable byte
  proxies, detached snapshots, and explicit byte overflow policies.
* `Skip` by length or forward absolute/relative offset, `Align`, per-field
  `byte_align`, and `ResumeByteAlignment`; configurable byte fill and optional
  verification with required physical input padding.
* Record and field byte/bit positions from actual traversal, explicit
  record-relative origins, and `measure_layout!` to refresh positions after
  mutation.
* Thirty-seven array/byte-array/layout fixtures in
  `tools/upstream_array_layout.rb`, bringing the pinned differential suite to
  **333 cases**. The existing mixed bit-order size difference remains checked
  explicitly; all common-subset wire bytes match independent fixtures.

This implements the feature scope of
[layout issue #9](https://github.com/ChickenParts/mruby-bindata/issues/9) and
most of [array issue #6](https://github.com/ChickenParts/mruby-bindata/issues/6).
The subsequent completion batch adds slice assignment and count removals. The
batch also advances the standalone, bounded I/O, inspection and differential
work without claiming their complete upstream APIs. See [array modes](arrays.md),
[array values](array-values.md), and [layout and field positions](layout.md)
for the implemented contracts and deliberate compatibility differences.

## P0 completion: public values and advanced formats

The remaining P0 feature scopes are implemented on the parameter, primitive
and bit cursor foundations:

| Area | Completed scope |
| --- | --- |
| Arrays [#6](https://github.com/ChickenParts/mruby-bindata/issues/6) | Slice assignment and count-taking `pop`/`shift`, normalization, retained Choice caches, atomic mutation failures and allocation limits. |
| Compound declarations [#7](https://github.com/ChickenParts/mruby-bindata/issues/7) | `endian :big_and_little` generated Be/Le variants, independent inheritance, mixed explicit fields and constructor dispatch. |
| Bounded I/O [#10](https://github.com/ChickenParts/mruby-bindata/issues/10) | Direct blocking stream output, short writes, packed bits, seeks, regions and standalone Buffer/Rest/CountBytesRemaining wrappers. |
| Random access [#11](https://github.com/ChickenParts/mruby-bindata/issues/11) | DelayedIO, explicit/automatic passes, scoped offsets, cycles, overlap policy, shared task/seek/extent budgets and bounded Skip scans. |
| Sections/transforms [#12](https://github.com/ChickenParts/mruby-bindata/issues/12) | Section fields/values, transform lifecycle, identity/XOR, nested logical streams, encoded sizes and independent expansion/work bounds. |
| Registry/parameters [#2](https://github.com/ChickenParts/mruby-bindata/issues/2) | Automatic names, namespace/prefix search, collision/ambiguity errors, mutually exclusive parameters and Method/UnboundMethod evaluation. |
| Primitive lifecycle [#5](https://github.com/ChickenParts/mruby-bindata/issues/5) | Shared/per-instance initialization, prototype `new`, public Base helpers and validated custom sizing hooks. Floats remain with their codec issue #13. |

The complete P0 set (#2 through #12) now has implementation, shared VM tests,
independent byte fixtures and documented compatibility decisions. Internal
upstream plugin/argument-processor machinery is replaced by the descriptor
architecture; it is not a promised extension ABI.

Next priorities are floating-point codecs (#13), remaining string/assertion
options (#14), inspection/tracing (#15), optional compression providers (#16),
and continued compatibility coverage (#17). Generic identity/XOR transforms
are included; external codecs remain optional and separately tracked.

See the [feature-parity tracker](https://github.com/ChickenParts/mruby-bindata/issues/1)
for prioritized type-system, compound-layout, and advanced I/O work. Keep
application-specific protocol definitions outside the generic library.

## C record generation

Build a small reusable emitter on a stable
schema description. Begin with fixed integers and one bounded trailing byte
field, generating C structures plus explicit encode/decode functions using the
standalone cursor API. Validate Ruby-to-C and C-to-Ruby interoperability using
the same golden bytes.

Do not infer wire offsets from host ABI layout. Define ownership and cleanup
for variable-size decoded data before emitting allocators. Reject Ruby procs
in generated schemas unless their meaning has an explicit declarative form;
arbitrary Ruby cannot be translated into portable C by assuming a field name.

## Additional format features

* IEEE 32/64-bit floating point with build capability checks and exact special
  value fixtures.
* String padding/trimming/truncation options and remaining assertion semantics.
* Inspection, debug names, field tracing and complete reflection APIs.
* Optional compression and transformation adapters after their common lifecycle
  and bounded I/O contracts are established.
* Optional nonallocating size calculation and compiled schema descriptors after
  profiling demonstrates which operations matter.

Each addition needs supported-feature documentation, malformed-input tests,
both byte orders when relevant, and independent vectors. Claims of upstream
compatibility must be limited to the tested semantics.

## Small-build profile

The default currently requires bigint for full-width integers on every supported
mruby integer configuration. If a consumer needs a smaller VM, add an explicit
profile with either a lossless two-word 64-bit type or clear unsupported-range
errors. Never silently route integers through Float or truncate them.

## Out of scope for this library

Connection management, request correlation, authentication, dispatch,
object ownership, and transport policy belong to application consumers. This library describes and validates
bytes; a schema is trusted program code, not a sandbox for untrusted scripts.
