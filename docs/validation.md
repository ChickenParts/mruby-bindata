# Initial implementation validation

Validated on December 14, 2026, before the initial implementation commit.

## Runtime matrix

| Runtime | Library test groups | Entire linked mrbtest suite | Example (initial run) |
| --- | ---: | --- | --- |
| CRuby 3.3.6, pure Ruby codec | 67 cases / 211 checks | Not applicable | Passed |
| mruby 3.4.0 | 78 passed | 905 passed, 2 skipped, 0 failed/crashed | Passed |
| mruby 4.1.1 | 78 passed | 1,135 passed, 14 skipped, 0 failed/crashed | Passed |
| mruby 4.1.1, `MRB_INT32` + `MRB_UTF8_STRING` | 78 passed | 1,191 passed, 8 skipped, 0 failed/crashed | Passed |

The mruby library tests comprise the same 67 behavioral cases plus 11 groups
exercising the native binding. Skips belong to upstream tests for optional VM
features such as backtraces, ObjectSpace, Unicode mode, and GC stress; none are
library skips. Builds start with the executable gems and this gem's declared
dependencies, so a large default gembox cannot hide an undeclared dependency.

The `MRB_INT32` configuration changes mruby's integer representation on the test
host. It is not a physical 32-bit CPU or cross-ABI test.

## Independent checks

* All 26 manually specified wire fixtures match the local implementation and
  upstream BinData 3.0.1 for bytes, sizes, and decoded values. The implementations
  run in separate CRuby processes.
* The upstream oracle checkout is
  [`055151897d52e94f8b703d91df3cacd0bdeba7a1`](https://github.com/dmendel/bindata/commit/055151897d52e94f8b703d91df3cacd0bdeba7a1),
  also pinned in CI.
* The portable C codec tests pass with C99, `-Wall -Wextra -Werror -Wconversion
  -pedantic`, and with AddressSanitizer plus UndefinedBehaviorSanitizer.
  LeakSanitizer was disabled in the local sandbox; the standalone codec has no
  heap allocation. CI runs the normal sanitizer configuration.
* The initial standalone example passed on CRuby and all three mruby configurations.
  Subsequent example and fixture revisions are validated by the current CI workflow.

## Cases covered

Integer extrema and byte orders; full unsigned 64-bit values; rejection outside
integer ranges; embedded NULs and UTF-8 byte counts; fixed and dynamic lengths;
nested records and arrays; computed lengths and assertions; independent schema
inheritance; malformed schema rejection; every truncated prefix of a
length-delimited record; partial blocking I/O; no-progress writes; aggregate resource
budgets; failed-read transactionality; cyclic defaults; allocation checks before
lazy array construction; detached snapshots and independent mutable defaults;
native argument validation; unaligned input positions; cursor atomicity and
sticky errors.

Actual mruby testing exposed differences in bigint boundary comparisons,
negative shifts, and mixed native/bigint arithmetic. The codec now uses
nonnegative magnitudes and explicit two's-complement bit inversion. The matrix
verifies those boundaries in the real VMs, including `INT32_MIN`, `INT64_MIN`,
and `UINT64_MAX`.

## Reproduce

Use the commands in [README](../README.md) and [the CI workflow](../.github/workflows/ci.yml).
When changing an mruby build's gem composition or integer configuration, use a
clean build directory to avoid reusing stale generated presymbol tables.

This validates the serializer and the example schemas. It does not claim a
completed application integration, a working C record generator, whole-BinData
compatibility, production fuzzing coverage, or measured performance improvements.
