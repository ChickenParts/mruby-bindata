# Feature implementation validation

Validated on December 14, 2026 for the P0 array and layout feature batch,
including the earlier integer, bitfield, parameter, compound, primitive and
bounded I/O foundations.

## Runtime matrix

| Runtime | Shared library tests | Entire linked mrbtest suite | Packet example |
| --- | ---: | --- | --- |
| CRuby 3.3.6, pure Ruby codec | 337 cases / 3,021 checks | Not applicable | Passed |
| mruby 3.4.0 | 349 groups / 3,231 checks | 1,176 passed, 2 skipped, 0 failed/crashed | Passed |
| mruby 4.1.1 | 349 groups / 3,231 checks | 1,406 passed, 14 skipped, 0 failed/crashed | Passed |
| mruby 4.1.1, `MRB_INT32` + `MRB_UTF8_STRING` | 349 groups / 3,231 checks | 1,462 passed, 8 skipped, 0 failed/crashed | Passed |

The mruby library groups comprise the same 337 behavioral cases plus 12 groups
exercising the native binding. The check totals were recorded with the shared
assertion harness in the real VMs. Final compiled `mrbtest` builds also passed
on all three configurations. Skips belong to upstream tests for optional VM
features; none are library skips. Builds start with the executable gems and
this gem's declared dependencies, so a default gembox cannot hide an undeclared
dependency.

`MRB_INT32` changes mruby's integer representation on the test host. It is not a
physical 32-bit CPU or cross-ABI test.

## Independent evidence

* All **333 differential cases** pass against upstream BinData 3.0.1, checking
  assigned values, bytes, decoded snapshots, and sizes. The earlier 89 fixtures
  remain, with 188 bitfield cases and 19 compound/custom-primitive/parameter
  cases, and 37 array/byte-array/layout cases. Local and upstream implementations
  run in separate CRuby processes.
  One documented difference is checked explicitly: the mixed bit-order fixture
  emits `a0 15 aa a3` in both libraries, but upstream reports size 3 while this
  implementation reports the actual size 4. Other compared results agree.
  Bit fixture bytes use an independent bit-string oracle; compound bytes are
  independently specified.
* The oracle checkout is
  [`055151897d52e94f8b703d91df3cacd0bdeba7a1`](https://github.com/dmendel/bindata/commit/055151897d52e94f8b703d91df3cacd0bdeba7a1),
  pinned in CI. The runner verifies version 3.0.1.
* Portable C codec tests pass under C99 with `-Wall -Wextra -Werror -Wconversion
  -pedantic`, and under AddressSanitizer plus UndefinedBehaviorSanitizer.
  LeakSanitizer is disabled in this local environment; the standalone codec
  has no heap allocation. Hosted CI uses the normal sanitizer configuration.
* The generic packet example passes on CRuby and all three mruby configurations.
* Cursor smoke checks additionally covered CRuby StringIO, a real file with a
  nonzero initial position, and an OS pipe. Shared tests use capability-specific
  stream doubles so the library need not require mruby's IO gem.

## New coverage

The original conformance and regression tests remain. Added cases cover:

* Byte-aligned 24/40/48/56/128-bit vectors, generic wider fields, both byte orders,
  signed extrema, huge positive/negative inputs, and every overflow policy.
* Getter/snapshot/wire agreement for assignments, defaults, computed integers,
  mutable integer arrays, and bounded wrappers.
* Standalone assignment, clear/default state, exact reads, failed-read
  transactionality, partial writes, and binary strings.
* Prepared descriptor reuse and immutable metadata, explicit registration
  collisions, recursive arrays, arrays of strings, and nested length references.
* Aggregate element/depth bounds before lazy construction; cyclic defaults;
  frozen valid arrays; detached nested snapshots.
* Nested buffer boundaries, exact completion, optional bounded padding, remaining
  counts, rest data, and reuse of an existing Reader without double charging.
* Forward-only and seekable sources, nonzero origins, unknown-size capability
  errors, short reads, parent/child ownership, zero-length regions, repeated
  seeks/rereads/overwrites, and direct region nesting limits.
* Every portable native byte width from one through eight, malformed native
  arguments, unaligned data, sticky errors, and cursor atomicity.
* Fixed/dynamic signed and unsigned bitfields, both bit orders, cross-byte and
  wide fixtures, native signed minima, shared packing, partial final bytes,
  bit/byte/order transitions, and byte/region limits before cursor access.
* Inline and standalone structs, compound blocks in arrays/buffers/choices,
  mixed endian fields, hidden and anonymous fields, and independent schemas.
* Choice caches, per-tag default alternatives, copy-on-change conversions,
  malformed selections, compound/custom branches, conditional inclusion,
  zero-wire virtual values, and detached mutable snapshots.
* Primitive get/set and BasePrimitive stream hooks, fixed point, Pascal strings,
  varints, private wire state, transactional failures, bounded custom I/O,
  default/explicit expression scope, and custom assertions.
* Inherited mandatory/optional/default parameters, scalar parameter wrappers,
  parent rebinding after reads/copies, nested array indices, deferred assertions,
  missing/forward/cyclic references, and field/parameter name collisions.
* Sentinel arrays with included terminators, prefix/index/element context,
  standalone and embedded parameter scopes, explicit count-resizing opt-in,
  clean EOF versus partial elements, and zero-progress rejection. Packed EOF
  writes must finish at a complete byte boundary.
* Standalone typed arrays and compact byte arrays, explicit growth and removal,
  shifted parent/index bindings, retained Choice alternatives, frozen binary
  backing storage, detached snapshots, NUL/high bytes, and byte overflow policies.
* Unknown-size EOF lookahead, exact byte budgets and probing headroom, shared
  region lookahead, no-op versus real seeks, malformed source results, and
  preservation of source exceptions on minimal mruby builds.
* Named/unnamed padding, arbitrary positive alignment boundaries, verified fill,
  absolute/record-relative targets, partial-bit origins, and checked padding
  before allocation, I/O or cursor alignment.
* Actual field byte/bit positions, custom primitive first-I/O positions,
  transactional read metadata, skipped/future fields, stale-layout rejection,
  mutable-value refresh, and temporary nested size measurements that preserve
  enclosing positions while keeping their own descendant positions queryable.
* Explicit `skip` DSL dispatch in records, primitives, choices and compound
  declaration blocks when the embedding host also defines a `skip` helper.

## Runtime-specific integer regressions

Actual VM testing exposed mruby differences in native/bigint equality, oversized
right shifts, retained leading zero limbs, negative-bigint subtraction, and
native-minimum normalization. The codec uses bounded positive shifts, explicit
sign bits, canonical positive masks, and exact negative reconstruction. Literal
validation compares full integer values, including inside compound assertions.

Regressions check decimal values and independently specified wire bytes so a VM
numeric-equality defect cannot make an incorrect result appear correct. Ordinary
Ruby operators inside user procs remain the host VM's behavior; these workarounds
do not patch mruby globally.

## Scope and reproduction

Use the commands in [README](../README.md) and [the CI workflow](../.github/workflows/ci.yml).
Changing an mruby build's gem composition or integer configuration requires a
clean build directory to avoid stale generated presymbol tables.

This evidence covers the implemented byte/bit types, array modes and values,
compound declarations, layout/positions, parameter resolver, custom primitive
hooks and bounded I/O. It does not claim
complete upstream parity, every compound DSL form, direct seekable output
streams, transformations, a C record generator, production fuzzing coverage,
or measured performance improvements. Remaining
surfaces are mapped in the [upstream inventory](upstream-inventory.md).
