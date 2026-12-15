# Standalone arrays and compact byte arrays

`BinData::Array` and `BinData::Uint8Array` provide the standalone value lifecycle
used by the integer and string classes: `new`, `assign`/`value=`, `read`,
`read_exact`, `write`, `to_binary_s`, `num_bytes`, `snapshot`, `clear`, and
`clear?`. They use the same descriptors, lazy parameters, validation, and
resource limits as record fields.

See [array read modes](arrays.md) for fixed counts, sentinel predicates,
EOF termination, and the distinction between read length and write length.

## Typed arrays

```ruby
numbers = BinData::Array.new([0x1234, 0x5678],
  :type => :uint16be, :initial_length => 2)

numbers.to_binary_s # => "\x12\x34\x56\x78"
numbers[1] = 9
numbers.snapshot    # => [0x1234, 9]

decoded = BinData::Array.read_exact("\x01\x02\x03\x04",
  :type => :uint16be, :initial_length => 2)
decoded.snapshot    # => [0x0102, 0x0304]
```

`type:` accepts a registered name, scalar or record class, prepared descriptor,
or `[type, parameters]` pair. Nested arrays, structs, choices, bitfields, and
custom primitives use their existing descriptors. Record children retain
their `parent` and element `index`; inserting or removing elements rebinds
those indices. Existing Choice objects retain their cached alternatives when
another element is inserted, removed, or replaced.

All read modes are available on the standalone class:

```ruby
terminated = BinData::Array.read("\x01\x02\0remaining",
  :type => :uint8, :read_until => lambda { element == 0 })
terminated.snapshot # => [1, 2, 0]

rest = BinData::Array.read_exact("\x01\x02",
  :type => :uint8, :read_until => :eof)
rest.snapshot       # => [1, 2]
```

The terminator is included. Sentinel predicates have `element`, `index`,
`array`, and access to their enclosing parameters. EOF mode rejects a partial
last element. Packed EOF arrays must finish on a whole-byte boundary when
writing, because padding bits would otherwise look like additional elements
on the next read.

### Collection operations

Both standalone classes include `Enumerable` and support:

| Operation | Behavior |
| --- | --- |
| `[]`, `at`, `first`, `last` | Read an element; `[]` also supports ranges or start/count slices. |
| `[]=`, `push`, `<<`, `concat`, `unshift`, `insert` | Assign or append normalized elements. Explicit writes beyond the end fill the gap with defaults. |
| `resize(count)` | Grow with independent defaults or remove trailing elements. |
| `pop`, `shift`, `delete_at` | Remove one element and return it, or return `nil` when absent. `pop(count)` and `shift(count)` return an Array of removed elements. |
| `length`, `size`, `empty?`, `each` | Ordinary collection inspection and iteration. |
| `index(value)`, `find_index(value)`, `find_index { ... }` | Find the first matching position. |
| `to_ary`, `to_a` | Obtain a Ruby Array; see the storage distinctions below. |

Indexed reads do not grow the collection. An out-of-range read returns `nil`;
only an explicit mutation can allocate new elements. Slice assignment accepts
`array[start, count] = values` and `array[range] = values`, including negative
indices, empty insertion ranges, and deletion with `[]`. Writing beyond the
end fills a typed array with element defaults and a byte array with zero bytes.
Negative counts and indices before the beginning raise before changing data.
On minimal mruby builds without Enumerator support, `each` requires a block.

`pop(count)` and `shift(count)` return a Ruby Array in the original order,
removing at most the current length. A zero count returns `[]`; omitting the
count returns one element or `nil`. Typed-array removals retain their compound
elements, while byte-array removals return byte Integers. These operations and
slice replacement check collection budgets before allocating their result.

```ruby
numbers = BinData::Array.new([1, 2, 3, 4], :type => :uint8)
numbers[1, 2] = [8, 9, 10]
numbers.snapshot # => [1, 8, 9, 10, 4]
numbers[-3..-2] = [7]
numbers.pop(2)    # => [7, 4]
numbers.snapshot # => [1, 8]
```

Slice replacement normalizes all incoming elements before replacing storage.
Invalid input preserves the old values. Surviving compound elements retain
their identities and cached Choice alternatives; their parent/index contexts
are rebound after movement. Replacement records and Choice values are copied
so changing a source object does not also change the destination slice. General
typed-array slices and count removals are local additions; the upstream
`Uint8Array` supports the corresponding collection operations through its
contained Ruby Array.

For standalone values, zero-argument `index` is the value's index in its
containing array, or `nil` when there is no containing array. This preserves
the parameter context API; use a search argument or a block to search values.
`BinData::Array#find_index_of(child)` searches by identity.

`BinData::Array#value` exposes its live Ruby Array. Its `to_ary`/`to_a` return a
shallow copy, so nested record and Choice values retain their identities.
`snapshot` recursively produces detached Ruby values. Use the wrapper's
mutation methods to normalize inserted values immediately and maintain the
`clear?` lifecycle flag. Direct mutations of the live Ruby Array are validated
during serialization.

`clear` resets a standalone value to its declared defaults. A fixed-length
array therefore returns to its declared length, rather than becoming empty.
Use `resize(0)` to explicitly empty the value.

### Fixed-length output remains strict

An explicit `initial_length:` controls the read count and is also checked
when writing. Collection operations can change the stored length, but a
subsequent write fails if that length disagrees with the declaration. For
formats whose assigned output length is intentionally independent of the
read count, opt in:

```ruby
numbers = BinData::Array.new([1, 2, 3],
  :type => :uint8, :initial_length => 1, :strict_length => false)
numbers.to_binary_s # => "\x01\x02\x03"
numbers.read("\x09\x08").snapshot # => [9]
```

Without `initial_length:` or `read_until:`, reads/defaults are empty and
assigned output may have any permitted length. `strict_length:` is accepted
only together with `initial_length:`.

## Compact byte arrays

`BinData::Uint8Array` and record `uint8_array` fields store their payload in a
binary String instead of retaining a Ruby Array of byte values. They accept
ordinary byte arrays, binary Strings, other byte-array values, and standalone
byte-array instances:

```ruby
bytes = BinData::Uint8Array.new([0, 128, 255], :initial_length => 3)
bytes.to_binary_s # => "\0\x80\xff"
bytes.snapshot    # => [0, 128, 255]
bytes[1] = 7

class Message < BinData::Record
  uint8 :count
  uint8_array :payload, :initial_length => :count
end

message = Message.read_exact("\x03\x01\x02\xff")
message.payload[1] = 9
message.payload.snapshot # => [1, 9, 255]
message.snapshot         # => {:count => 3, :payload => [1, 9, 255]}
```

**The `uint8_array` field getter and standalone `value` return a
`BinData::ByteArrayValue`, not a Ruby Array.** This mutable proxy provides the
collection operations listed above. `snapshot`, `to_ary`, and `to_a` return
detached Ruby Arrays; `to_binary_s` on the proxy returns a detached binary
String. The backing String is frozen and replaced on mutation. Editing a
snapshot or an exported binary String does not modify the field. Equality
supports byte arrays and ordinary Ruby Arrays.

Unlike the standalone wrapper's lifecycle reset, `ByteArrayValue#clear`
empties the proxy. `replace`/`assign` replace its bytes. A fixed-length field
still checks its declared size on its next write.

Byte arrays support fixed `initial_length:` or `read_until: :eof`, with the
same `strict_length: false` write opt-in. Predicate termination belongs to
the general Array type; a byte-array predicate is rejected at schema creation.
Fixed byte-array defaults contain the declared number of zero bytes. No
length declaration means an empty default and an empty read, while assigned
output remains flexible.

Byte arrays always start at the next whole byte, including an empty EOF
tail after a packed header. For the general Array type, use explicit
`byte_align: 1` when that alignment is part of the format; its elements may
themselves be packed bitfields.

### Byte overflow is explicit

Byte values are Integers in `0..255` by default. Invalid assignments fail
before replacing the byte array. `overflow: :wrap` or `:saturate` provides
the same opt-in policy as integer fields, including inherited record defaults:

```ruby
BinData::Uint8Array.new([-1, 256, 257], :overflow => :wrap).snapshot
# => [255, 0, 1]

BinData::Uint8Array.new([-1, 256, 257], :overflow => :saturate).snapshot
# => [0, 255, 255]
```

Binary Strings already contain valid bytes and are copied as bytes, independent
of character encoding. No `pack`/`unpack`, general-purpose IO, or optional
array-extension gem is required.

## Reusable parameterized classes

The classes support declared parameters and the type registry:

```ruby
class CountedBytes < BinData::Uint8Array
  mandatory_parameter :count
  default_parameter :initial_length => :count
end

class BytePairs < BinData::Array
  default_parameter :type => [:array, {:type => :uint8, :initial_length => 2}]
end

CountedBytes.new([1, 2], :count => 2).to_binary_s
BytePairs.new([[1, 2], [3, 4]]).snapshot
```

Use `field CountedBytes, :payload, :count => :earlier_count` in a record, or
register a subclass with `BinData.register`. Supplied expressions use their
containing scope; class defaults use the standalone object's declared
parameters. Field getters continue to expose descriptor values: ordinary
arrays for typed arrays and compact proxies for byte arrays.

## Resource limits and compatibility

Both types share `max_bytes`, `max_array_length`, `max_total_elements`, and
`max_depth` with the surrounding operation. Default expansion and explicit
growth check element limits before allocation. Byte-array snapshots and
copies also charge their byte count as array elements, preventing compact
storage from bypassing limits when it expands into Ruby values. Nested arrays
charge their own entries as well as their child entries. Stream writes use
the checked partial-write loop shared by standalone values.

EOF on an unknown-size stream uses at most one byte of lookahead. If the
stream lacks an EOF indication, exhausting `max_bytes` exactly requires a
known Reader length or one byte of probing headroom. See [binary I/O](io.md)
and [array read modes](arrays.md) for the common cursor rules.

The comparison baseline is upstream BinData 3.0.1's
[`array.rb`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/array.rb)
and
[`uint8_array.rb`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/uint8_array.rb).
The deliberate differences are:

| Behavior | This implementation |
| --- | --- |
| Indexed reads beyond the end | Return `nil` without allocating. Upstream typed arrays may extend themselves. |
| Fixed output length | Strict by default; `strict_length: false` explicitly permits resizing. |
| Truncated EOF element | Raises a truncation error instead of dropping the partial element. |
| Typed array elements | Reuse descriptor values rather than wrapping every integer in a standalone object. |
| Byte-array representation | One binary String plus an array-like proxy; snapshots remain Ruby Arrays. |
| Fixed byte-array defaults | Zero-filled to `initial_length`, while upstream Uint8Array starts empty. |
| Byte overflow | Raises unless `:wrap` or `:saturate` is explicitly selected. |

These choices preserve existing strict serialization and bounded resource
behavior while allowing upstream-style array declarations and lifecycle APIs.
