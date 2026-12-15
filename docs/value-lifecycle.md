# Data-object lifecycle and standalone wrappers

`BinData::Record` and `BinData::Scalar` inherit from `BinData::Base`. Integer,
bit, string, array, layout, and wrapper classes use the Scalar branch;
`BasePrimitive` and `Primitive` supply custom codecs on that branch. All share
the same immutable type descriptors and bounded I/O used by record fields.

## Construction, reset, and prototypes

A scalar constructor accepts an optional value, a parameter Hash, and an
optional parent. A parameter Hash can be supplied alone. `new(nil)` creates an
unassigned object; assigning `nil` explicitly remains subject to its type's
validation. Records accept a values Hash and a separate parameters Hash.
Wrappers containing a record accept the same pair of Hashes:

```ruby
number = BinData::Uint16le.new(42, :initial_value => 7)
number.clear
number.value  # => 7
number.clear? # => true

class Header < BinData::Buffer
  default_parameter :length => 3
  uint8 :kind
  uint16le :identifier
end

header = Header.new({:kind => 1, :identifier => 513}, {})
header.to_binary_s # => "\x01\x01\x02"
```

Instance `new` implements the prototype API. It clones configured shared
state, resets per-instance state, and optionally assigns a new value. Its
second argument replaces the parent; omitting it retains the prototype's
parent. A prototype's current value does not become the new default.

```ruby
prototype = BinData::Uint16le.new(99, :initial_value => 7)
prototype.new.value     # => 7
prototype.new(42).value # => 42
prototype.value         # => 99

items = BinData::Array.new(:type => prototype, :initial_length => 2)
items.snapshot          # => [7, 7]
```

A scalar or record instance can also be a field/array `type:` specification.
That use retains its type configuration and independently constructs values;
it does not inject the prototype's assigned payload. Extra options alongside
a prototype are rejected because its schema is already configured. Ordinary
class construction still runs shared initialization for the resulting
descriptor scopes; application code that specifically needs shared hook state
should use the instance `new` API.

`clear` resets a value to its declared defaults and returns the object. A
fixed-length array returns to its declared length; `resize(0)` explicitly
empties it. `clear?` tracks assignment/read state, with materialized compound
children participating where they expose their own lifecycle. Mutating a raw
Ruby Array or String obtained from a field does not produce assignment events;
serialization still validates the resulting value.

### Lifecycle extension hooks

The protected `initialize_shared_instance` hook runs once during class
construction, after parameters and the descriptor are available. The protected
`initialize_instance` hook follows it and also runs for `clear` and instance
`new`. Overrides should call `super` and initialize mutable per-instance state
in the second hook:

```ruby
class TaggedByte < BinData::Uint8
  attr_reader :scratch

  protected

  def initialize_shared_instance
    super
    @lookup = [0, 1, 2, 3].freeze
  end

  def initialize_instance
    super
    @scratch = []
  end
end
```

Immutable parameter maps, descriptors, and explicitly shared hook state are
retained by a prototype clone. Scalar values, a Primitive's private wire record,
record fields, parameter cycle guards, and active traversal state are reset.
This avoids carrying a previous read or a cached compound value into a fresh
instance.

## Reads, writes, and callbacks

Class and instance `read`/`read_exact` accept a block. The block receives the
data object after its sequential data is staged, while the operation's cursor
is available for delayed I/O. Instance callbacks receive the original receiver.
The library completes automatic delayed work and validation before committing
the operation. Failed reads restore the previous scalar/record values; custom
primitive reads also restore private wire fields and hook instance state.
Input consumption is not rolled back by an ordinary failed read.

`to_binary_s`, `to_hex`, `write`, and `write_direct` accept the corresponding
write block. It runs inside serialization so it can complete explicitly
delayed output. Buffered `write(stream)` constructs and validates its bytes
before its checked partial-write loop sends them to the stream. Direct output
may already have emitted data when an operation fails; see [binary I/O](io.md).

Passing an existing `Reader` or `Writer` retains that cursor's operation
limits. Existing Writer calls preserve packed-bit state across values:

```ruby
writer = BinData::Writer.new(BinData::Context.new({}))
BinData::Bit3.new(5).write(writer)
BinData::Bit5.new(13).write(writer)
writer.bytes # => "\xad"
```

`to_hex` returns lowercase hexadecimal bytes without requiring `pack` or
`unpack`. `pretty_print` sends a detached snapshot to the printer. `bit_aligned?`
identifies standalone bit values. Data-object debug names follow available
record/array ownership; ordinary integer record getters remain Ruby integers.
Record-level byte/bit positions are described in [layout](layout.md).

## Size hooks

The default `num_bytes` serializes into a bounded temporary writer. A custom
Scalar or Record subclass may implement protected `do_num_bytes` to calculate
a size directly. The result must be a finite nonnegative number; `num_bytes`
rounds it upward to a whole byte and applies `max_bytes`.

A size override does not reserve output or relax the encoder's checks. Actual
writes continue to check byte, element, depth, region, and output-extent limits.
Record serialization uses the actual byte layout rather than summing child
size estimates. A hook that can calculate its answer without allocating an
encoded String can avoid the temporary serialization cost of a standalone
size query.

## Buffer

`BinData::Buffer` wraps `type:` in a fixed `length:` region. It supports scalar
types, record classes, prototypes, and inline subclass declarations. Child
field methods and indexing delegate to the exposed child; `assign`, `clear`,
and I/O methods belong to the wrapper.

```ruby
object = BinData::Buffer.new(0x1234, :type => :uint16le, :length => 2)
object.to_binary_s # => "\x34\x12"
object.num_bytes   # => 2
object.raw_num_bytes # => 2

too_large = BinData::Buffer.new('abc', :type => :rest, :length => 2)
too_large.num_bytes     # => 2: declared region size
too_large.raw_num_bytes # => 3: actual child output size
```

`raw_num_bytes` serializes the child outside the wrapper's fixed region using
the selected limits. `num_bytes` reports the declared length even when the
current child will not fit. Writing `too_large` raises; output is never silently
truncated. Exact region completion is the default. `exact: false` allows short
output to be padded with zero bytes and consumes unread bytes at the end of a
read region. It does not allow overflow.

Inline wrappers follow the existing compound DSL: one declaration represents
that child type; multiple declarations form a Struct. Parameters and inherited
declarations use the same lazy scope and namespace lookup as other reusable
types. A wrapper with inline declarations rejects a conflicting `type:`.

## Rest and CountBytesRemaining

`BinData::Rest` reads all remaining bytes in its current known region and
writes its assigned binary String unchanged. It defaults to an empty String
and delegates ordinary String inspection methods. A surrounding Buffer or
an explicitly bounded Reader supplies its read boundary.

`BinData::CountBytesRemaining` reads the number of remaining bytes without
consuming them. It defaults to zero, accepts a nonnegative assigned Integer,
and emits no bytes. `read_exact` consequently succeeds only when no bytes
remain after the read. Remaining counts are byte counts; packed-bit rules are
the same as on the shared cursor.

```ruby
reader = BinData::Reader.new('abcd', BinData::Context.new({}))
reader.read(1)
BinData::CountBytesRemaining.new.read(reader).value # => 3
BinData::Rest.new.read(reader).value                # => 'bcd'
```

Both operations raise `CapabilityError` before consuming an unknown-length
stream. This makes the format's boundary explicit and preserves bounded reads.
The same classes can be used as record fields or array element types.

## Upstream extension boundary

This lifecycle follows the pinned upstream BinData 3.0.1
[`Base`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/base.rb),
[`Buffer`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/buffer.rb),
[`Rest`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/rest.rb), and
[`CountBytesRemaining`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/count_bytes_remaining.rb)
APIs where the public contract is compatible with bounded descriptors.

Upstream argument processors, plugin mixins, and internal `Framework#do_read`
and `do_write` are represented by descriptors and documented custom primitive
hooks rather than exposed as separate extension points. Unknown parameter
names remain strict, computed assignment raises, and buffers reject overflow.
The implementation does not promise upstream's typed-object identity for every
record field. These architecture decisions are separate from the supported
prototype, initialization, size, and wrapper APIs.
