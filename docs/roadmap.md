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

## Next: upstream feature parity

Finish the shared parameter/parent/index resolver and custom primitive hooks,
then build bitfields, inline structs, sentinel/EOF arrays, choices, and layout
operations on those foundations. Continue advanced file-format I/O through
sections, delayed offsets, pattern skips, and optional transforms. These remain
P0 work; they do not depend on finishing lower-priority performance features.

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

* Bitfields with explicit bit order and byte-boundary behavior.
* IEEE 32/64-bit floating point with build capability checks and exact special
  value fixtures.
* Tagged choices and conditional fields, with unknown-tag behavior specified.
* Padding/alignment, custom primitive adapters, and sentinel/EOF arrays.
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
