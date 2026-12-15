# Structs, choices and virtual fields

These declarations share the same type descriptors, binary cursors and limits
as ordinary record fields. They work in CRuby and mruby without `eval`,
`pack`/`unpack`, or a dependency on the host IO library.

## Inline and standalone structs

An inline `struct` defines an independent nested record:

```ruby
class Header < BinData::Record
  endian :big

  uint8 :kind
  struct :dimensions do
    uint16 :width
    uint16le :height
  end
end

header = Header.new(:kind => 1,
                    :dimensions => { :width => 0x1234, :height => 0x5678 })
header.to_binary_s                  # "\x01\x12\x34\x78\x56"
header.dimensions.width             # 4660
header.snapshot
# { :kind => 1, :dimensions => { :width => 4660, :height => 22136 } }
```

Nested declarations inherit the containing schema's default endian and
overflow policy. Explicit types such as `uint16be` and `uint16le` can coexist
in one struct. Structs do not introduce host-dependent alignment or padding.
Every record instance has its own nested values, including lazy defaults.

`BinData::Struct` also accepts a data-driven schema. Each declaration is
`[type, name, options]`, with the options Hash optional:

```ruby
fields = [[:uint8, :kind], [:uint16be, :number]]
record = BinData::Struct.new({ :kind => 2, :number => 0x1234 },
                             :fields => fields)
parsed = BinData::Struct.read_exact("\x02\x12\x34", :fields => fields)

record.number = 7
record.to_binary_s                  # "\x02\x00\x07"
```

With one argument, `Struct.new` interprets the Hash as schema parameters; with
two arguments, the first Hash contains values and the second contains schema
parameters. A declaration block is also supported:

```ruby
record = BinData::Struct.new do
  uint8 :kind
  uint16be :number
end
record.assign(:kind => 2, :number => 0x1234)
```

The same schema can be used as an array element or a choice alternative:

```ruby
array :pairs, :initial_length => 2,
              :type => [:struct, { :fields => [[:uint8, :x], [:uint8, :y]] }]
```

An array or buffer block with one declaration uses that declaration as its
contained type. A block with multiple declarations creates a struct:

```ruby
array :numbers, :initial_length => 3 do
  uint16be
end

array :points, :initial_length => 2 do
  uint8 :x
  uint8 :y
end

buffer :header, :length => 3 do
  uint8 :kind
  uint16be :number
end
```

Explicit `:type` and a contained declaration block are mutually exclusive.
Likewise, an inline struct block cannot also supply `:fields`. Duplicate and
reserved field names fail while the schema is prepared. Once a schema is used,
its field list is immutable; editing the caller's original declaration arrays
or parameter Hashes does not change it.

## Tagged choices

A `choice` maps a selection value to a declared type. A symbol selection refers
to a parameter or earlier field, and a Proc can compute the selection:

```ruby
class Entry < BinData::Record
  uint8 :kind
  choice :payload, :selection => :kind,
                   :choices => { 1 => :uint8, 2 => :uint16be }
end

entry = Entry.new(:kind => 2, :payload => 0x1234)
entry.to_binary_s                    # "\x02\x12\x34"
entry.payload                        # 4660
```

Choice keys may be Integers, Strings or booleans. The special key `:default`
declares the fallback type. Other Symbol keys and `nil` keys are rejected,
matching upstream's restriction on Symbol keys. Integer selection compares
the complete value, including integers wider than the native mruby word size.
String schema keys are copied and frozen.

An Array of choices uses its indices as keys; `nil` entries represent missing
alternatives. Nested type parameters use the usual `[type, options]` form.
Reusable Record classes, custom Primitive classes, arrays, buffers, structs
and other choices can all be alternatives.

The choice block syntax uses the key where a record declaration normally uses
a field name:

```ruby
choice :payload, :selection => :kind do
  uint8 1
  struct 2 do
    uint16be :width
    uint16be :height
  end
  string :default, :length => 4
end
```

All alternatives in a choice block must have keys, or all must omit them.
When every key is omitted, alternatives receive consecutive indices starting
at zero. Duplicate keys are rejected.

An unknown selection raises `IndexError` when accessed and `DecodeError`
when read from the wire. Serialization also rejects unknown selections;
depending on whether failure occurs while obtaining a lazy default or while
writing, the error is `IndexError` or `EncodeError`. A selection of `nil` always
fails, even with a fallback. An explicit fallback is the only way to accept
unknown tags; no type name is taken from the input stream.

### Changing the selection

By default, each selection retains an independent cached value. Changing the
tag selects that branch's previous value, or its default on first use:

```ruby
entry = Entry.new(:kind => 1, :payload => 7)
entry.kind = 2
entry.payload                        # 0
entry.payload = 0x1234
entry.kind = 1
entry.payload                        # 7
```

Different unknown tags using the same `:default` type also keep separate
values. Compound branch getters return mutable nested Records, so assignments
such as `entry.payload.width = 100` update the selected branch.

With `:copy_on_change => true`, activating a different selection copies the
previously active value into the destination type. This is useful when the
selection controls a representation, such as endian, rather than the meaning
of the value:

```ruby
order = :big
number = BinData::Choice.new(
  :selection => lambda { order == :big ? 0 : 1 },
  :copy_on_change => true,
  :choices => { 0 => :uint16be, 1 => :uint16le }
)
number.assign(0x1234)
number.to_binary_s                   # "\x12\x34"
order = :little
number.to_binary_s                   # "\x34\x12"
```

The destination type's normal assignment and overflow rules apply. Copying a
value that does not fit a strict integer destination raises `RangeError`;
an explicitly wrapping destination applies its wrapping policy. Compound
values are copied through detached snapshots, allowing compatible but
different Record classes without sharing mutable strings or child records.

Choice fields expose the selected scalar or Record directly. Array elements
that are choices retain small choice objects so their per-selection state can
survive changes. These objects expose `snapshot`, `assign`, `to_i` and delegated
branch methods. A containing Record's `snapshot` always returns ordinary
detached arrays, hashes, strings and scalar values.

### Reusable and standalone choices

`BinData::Choice.new` accepts choice parameters; `assign`, `value`, `snapshot`,
`read`, `read_exact`, `write`, `to_binary_s`, `num_bytes` and `clear` follow the
standalone scalar API. `selection` reports the current discriminator.

A subclass can declare reusable alternatives and a default selection:

```ruby
class SmallNumber < BinData::Choice
  default_parameter :selection => 0
  uint8 0
  uint16be 1
end

SmallNumber.new(7).to_binary_s        # "\x07"
SmallNumber.new(0x1234, :selection => 1).to_binary_s
                                      # "\x12\x34"
```

Choice subclasses inherit their parent's alternatives. A used choice schema
rejects further declarations.

## Virtual, hidden, conditional and unnamed fields

`virtual` stores or computes a value without consuming any wire bytes. It can
also assert a relationship between fields:

```ruby
uint8 :width
uint8 :height
virtual :area, :value => lambda { width * height }
virtual :valid_dimensions, :assert => lambda { |_value| width > 0 && height > 0 }
```

Its default value is `nil`; `:initial_value` provides a mutable stored value,
and `:value` provides a computed read-only value. Assertions use the same
read/write errors as ordinary fields. Standalone `BinData::Virtual` uses the
same descriptor and has a zero-byte encoding.

`hide :name` on a Record, `:hide => true` on a field, and a struct's
`:hide => [:name, ...]` exclude fields from snapshots while preserving their
wire representation and named access. A `nil` field name is unnamed: it still
occupies wire space but has no accessor or snapshot entry. `:onlyif` excludes a
field from reading, writing, sizing and snapshots when its condition is false.
These controls compose with structs, choices and virtual values.

## Limits and compatibility boundaries

Compound reads and writes share the enclosing operation's byte, array-element
and nesting limits. Buffer alternatives preserve the active bounded region.
Unknown alternatives cannot trigger arbitrary type lookup, and cached
selection counts are limited by the active `max_array_length` setting.
Recursive data-driven schemas stop at the descriptor nesting limit.

This implementation includes inline structs, tagged choices, generated
`endian :big_and_little` variants and namespace/prefix lookup. See
[registry and endian variants](registry_and_parameters.md) for construction
and inheritance rules. [Layout](layout.md) provides automatic field alignment
and record-level offset queries; ordinary scalar fields still return Ruby
values rather than upstream typed field objects.
