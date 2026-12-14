# Feature implementation validation

Validated on December 14, 2026 for the first P0 type and I/O feature batch.

## Runtime matrix

| Runtime | Shared library tests | Entire linked mrbtest suite | Packet example |
| --- | ---: | --- | --- |
| CRuby 3.3.6, pure Ruby codec | 171 cases / 1,748 checks | Not applicable | Passed |
| mruby 3.4.0 | 183 groups / 1,958 checks | 1,010 passed, 2 skipped, 0 failed/crashed | Passed |
| mruby 4.1.1 | 183 groups / 1,958 checks | 1,240 passed, 14 skipped, 0 failed/crashed | Passed |
| mruby 4.1.1, `MRB_INT32` + `MRB_UTF8_STRING` | 183 groups / 1,958 checks | 1,296 passed, 8 skipped, 0 failed/crashed | Passed |

The mruby library groups comprise the same 171 behavioral cases plus 12 groups
exercising the native binding. The check totals were recorded with the shared
assertion harness in the real VMs. Final compiled `mrbtest` builds also passed
on all three configurations. Skips belong to upstream tests for optional VM
features; none are library skips. Builds start with the executable gems and
this gem's declared dependencies, so a default gembox cannot hide an undeclared
dependency.

`MRB_INT32` changes mruby's integer representation on the test host. It is not a
physical 32-bit CPU or cross-ABI test.

## Independent evidence

* All **89 independent differential cases** match upstream BinData 3.0.1 for
  applicable assigned values, bytes, decoded snapshots, and sizes. The original
  26 fixtures remain, with 63 additional wide-integer, saturation, and standalone
  cases. Local and upstream implementations run in separate CRuby processes.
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

This evidence covers the implemented byte types and bounded I/O. It does not
claim complete upstream parity, custom primitive hooks, bitfields, all compound
DSL forms, direct seekable output streams, transformations, a C record generator,
production fuzzing coverage, or measured performance improvements. Remaining
surfaces are mapped in the [upstream inventory](upstream-inventory.md).
