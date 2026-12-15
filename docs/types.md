# Types, integer policies, and standalone values

The library uses immutable type descriptors for record fields, recursive array
elements, and standalone scalar values. `BinData.type(:uint24le, overflow: :wrap)`
returns a prepared descriptor. Use it with `field descriptor, :name`, or as an
array's `type:`. A prepared descriptor rejects additional parameters; create a
new descriptor to change its policy. `Record.fields` exposes named fields with
`descriptor`, `kind`, `options`, `bits`, `signed`, and `endian` metadata.

Descriptor metadata and nested descriptors are frozen. Initial-value objects
are copied when materialized; user-provided procs remain trusted Ruby code.
Records and scalar objects own their materialized values.
The descriptor contract separates normalization, default construction, reading,
and writing. `Primitive` and `BasePrimitive` expose the documented custom codec
and lifecycle hooks on this foundation; see [primitives](primitives.md) and
[value lifecycle](value-lifecycle.md).

## Integer vocabulary

Named record methods and standalone classes cover every multiple of eight from
8 to 128 bits, including 24, 40, 48, 56, and 128. Examples are `uint24le`,
`int48be`, `BinData::Uint24le`, and `BinData::Int128be`. Unsuffixed multi-byte
fields require a containing `endian` declaration or an `endian:` parameter.
Unsuffixed standalone classes require the parameter. Eight-bit types default to
little endian, which does not change their single-byte representation.

For arbitrary bounded widths:

```ruby
class Identifier < BinData::Record
  integer :number, bits: 256, signed: false, endian: :big
end

unsigned = BinData::Uint.new(1 << 200, bits: 256, endian: :big)
signed = BinData::Int.new(-1, bits: 256, endian: :little)
```

`bits:` must be an Integer, positive, divisible by eight, and at most 65,536.
This independent schema bound caps a single conversion at 8 KiB of output.
Operation byte limits are checked before conversion. Non-byte-aligned integers
belong to the separate bitfield work; they are rejected by this API.
Named types reject conflicting `bits:`, `signed:`, and `endian:` options.

The C codec and mruby native binding handle widths 8 through 64 in every
eight-bit increment. Wider fields use the shared Ruby byte codec. Both paths
retain exact integers, including on `MRB_INT32`; neither uses Float as storage.

## Overflow and normalization

| Policy | Unsigned 8-bit assignment of 256 | Unsigned assignment of -1 | Signed 8-bit assignment of 128 |
| --- | ---: | ---: | ---: |
| `:raise` (default) | `RangeError` | `RangeError` | `RangeError` |
| `:wrap` | 0 | 255 | -128 |
| `:saturate` | 255 | 0 | 127 |

Wrapping is modulo 2 raised to the declared width, followed by signed
two's-complement interpretation when requested. Saturation selects the nearest
representable endpoint. Policies reject non-Integer input rather than coercing
strings or fractional values.

`overflow :wrap` in a Record sets the default for subsequent integer
declarations and parameterized array element types. Subclasses inherit the
default. A per-field or per-element `overflow:` overrides it. A nested Record
class retains its own declared policies. Standalone values accept `overflow:`
in their constructor parameters. Prepared descriptors retain their own policy.

Normalization occurs on assignment and on evaluation of lazy defaults or
computed values. Getters, snapshots, and serialization expose the normalized
integer. Integer elements edited through an ordinary Ruby array are normalized
in place when the containing field is next accessed, snapshotted, or encoded.
Assertions remain read/write checks. A frozen array must already contain
normalized values; normalization does not bypass Ruby's freezing rules. Existing field getters remain plain Ruby
values; standalone wrappers are optional.

Overflow policies apply to serialized integer values. Lengths, array counts,
offsets, byte budgets, and seek budgets use checked nonnegative arithmetic.
A wrapped or saturated length field still has to match the actual data being
serialized, or the write fails.

## Standalone scalar lifecycle

```ruby
value = BinData::Uint24le.new(0x123456)
value.snapshot                       # 1193046
value.to_binary_s                     # "\x56\x34\x12"
value.num_bytes                      # 3
value.assign(7)
value.value = 8
value.to_i                           # 8
value.clear
value.clear?                         # true
value.snapshot                       # 0

BinData::Uint24le.read_exact("\x56\x34\x12").snapshot
BinData::String.new("A\0B", length: 3).to_binary_s
BinData::Stringz.new('name', max_length: 8).to_binary_s
```

Constructors accept an optional value followed by a parameters Hash. A lone
Hash supplies parameters, so `BinData::Uint8.new(initial_value: 7)` is lazy.
`clear` restores the unassigned default; reading or assigning clears `clear?`.
Computed `value:` instances are read-only, matching computed record fields.
`snapshot` detaches strings. Failed reads preserve the existing scalar value.

Class reading uses `Type.read(source, parameters = {}, limits = {})`; instance
reading uses `value.read(source, limits = {})`. Both have a String-only
`read_exact` counterpart. `write(stream, limits = {})` handles partial blocking
writes; `to_binary_s` and `num_bytes` accept the same operation limits.
Passing an existing Reader to `read` reuses its context and bounds; additional
limits are rejected because the Reader already owns the budget.

No broad Ruby numeric operator forwarding or implicit numeric coercion is
implemented. Use `snapshot`, `value`, or `to_i`. `String` keeps exact write-length
requirements; clearing it does not invent padding for a nonzero fixed length.

## Recursive arrays and registration

```ruby
class Table < BinData::Record
  uint8 :columns
  array :rows,
    type: [:array, {type: [:string, {length: 2}], initial_length: :columns}],
    initial_length: 3
end
```

Type specifications accept symbols, Record or Scalar classes, prepared
descriptors, and `[type, parameters]` pairs. Element expressions have their own
`index` and can resolve declared parameters and containing fields through
parent scopes. Fixed-count arrays use `initial_length` and require matching
output lengths by default; `strict_length: false` permits explicit output
resizing. `read_until` supports predicates and `:eof`. With neither count nor
termination mode, arrays initialize/read empty and can serialize assigned values.
See [array modes](arrays.md) for termination, truncation and packed-bit rules,
and [array values](array-values.md) for standalone Array and Uint8Array APIs.
Nested arrays contribute to aggregate element and compound-depth budgets.
Computed scalar types inside a buffer retain read-only getter behavior.
Assertions and computed-value checks inside arrays or buffers run after the
containing record has finished decoding, so later fields are available.

`BinData.register(:name, Klass)` accepts Record/Scalar subclasses and configured
prototypes. Repeating the identical registration is harmless; replacing a
different type or a built-in name raises `SchemaError`. Named classes also
register automatically under underscored names. Namespace/prefix lookup,
collision rules, inherited declarations and callable parameter scopes are
described in [registry and parameters](registry_and_parameters.md).

See [compatibility](compatibility.md), [bounded I/O](io.md), and the
[pinned upstream inventory](upstream-inventory.md) for the remaining gaps.
