# Roadmap

## 0.1: usable binary records

Implemented in this repository:

* A mrbgem with a CRuby reference path and portable C integer/byte cursors.
* Exact signed/unsigned integer codecs, explicit byte order, binary strings,
  NUL-terminated strings, nested records, and arrays.
* Defaults, computed scalar lengths, assertions, strict input/output validation,
  and cumulative resource budgets.
* BAWK framing/payload examples, independent byte fixtures, upstream differential
  checks, shared mruby/CRuby tests, and native sanitizer tests.

The initial implementation deliberately exposes a manageable subset. A feature
is added when a concrete format needs it and its encoding/decoding semantics
can be tested independently of the implementation.

## Next: finish the BAWK integration

Follow [the integration checklist](bawk.md). Keep the existing ChickenRPC schema
model in charge of endpoints, opcodes, requests, responses, and dispatch. Use
the serializer beneath it. The byte-array migration is a wire-format change
that must be coordinated with the C receiver.

## C record generation

Extend the existing generator, or build a small reusable emitter on a stable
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
* Padding/alignment, custom primitive adapters, and arrays of variable-size
  elements.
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

Connection management, request correlation, authentication, window dispatch,
object ownership, shared-memory allocation, and asset transfer policy belong
to consumers such as ChickenRPC and BAWK. This library describes and validates
bytes; a schema is trusted program code, not a sandbox for untrusted scripts.
