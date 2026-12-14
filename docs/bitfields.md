# Bit-aligned integers

Bit fields pack adjacent values into a shared byte stream. They work in records,
arrays, nested records, bounded buffers and standalone values. All widths from
1 through 65,536 bits are supported; widths need not be multiples of eight.

```ruby
class Header < BinData::Record
  bit3 :version
  bit9 :identifier
  sbit5 :adjustment
end

header = Header.new(:version => 5, :identifier => 0x12f, :adjustment => -7)
header.to_binary_s # => "\xb2\xfc\x80".b
Header.read_exact(header.to_binary_s).snapshot
# => { :version => 5, :identifier => 303, :adjustment => -7 }
```

The final seven unused bits in this example are zero padding. Reading ignores
the contents of padding bits, including nonzero padding in an existing file.
`read_exact` still rejects extra **bytes** after the record.

## Type forms

| Record/descriptor type | Standalone class | Meaning |
| --- | --- | --- |
| `bit3`, `bit17`, `bit129`, … | `Bit3`, `Bit17`, `Bit129`, … | Unsigned fixed width; big bit order by default |
| `sbit3`, `sbit17`, `sbit129`, … | `Sbit3`, `Sbit17`, `Sbit129`, … | Signed two's complement fixed width |
| `bit3le`, `sbit17le`, … | `Bit3le`, `Sbit17le`, … | Explicit little bit order |
| `bit3be`, `sbit17be`, … | `Bit3be`, `Sbit17be`, … | Explicit big bit order |
| `bit`, `sbit` | `Bit`, `Sbit` | Width supplied by `nbits:` or `bits:` |
| `bit_le`, `sbit_le` | `BitLe`, `SbitLe` | Dynamic width, explicit little bit order |
| `bit_be`, `sbit_be` | `BitBe`, `SbitBe` | Dynamic width, explicit big bit order |
| `bitfield` | Use `Bit` or `Sbit` | Dynamic width with optional `signed: true` |

Named standalone classes are created on demand. All these types also work
through `BinData.type`, `field` and array element descriptors:

```ruby
class Samples < BinData::Record
  uint8 :width
  array :values, :type => [:sbit, { :nbits => :width }], :initial_length => 3
end

sample = BinData::Sbit.new(-7, :nbits => 5)
sample.snapshot    # => -7
sample.to_binary_s # => "\xc8".b
sample.num_bytes   # => 1
```

`nbits:` and `bits:` are aliases; supplying both is an error. A dynamic width
can be an Integer, a field/parameter Symbol, or a Proc evaluated in the owning
value's parameter context. The result must be an Integer in 1..65,536 before
the cursor reads or writes any bytes. A Symbol naming a later field in the
same record is rejected when the schema is validated.

An explicit fixed-width name rejects conflicting width or signed options.
An `le`/`be` suffix rejects a conflicting order option. The descriptor's
`bits` property holds its literal width or its width expression.

## Bit order and byte endian

The default bit order is **big**, independently of a record's `endian` setting
for byte-aligned integers. `bit_order: :big` and `bit_order: :little` select
the order for a bit field. `endian:` is an alias on a bit descriptor only;
it does not change byte integer behavior. Supplying conflicting aliases is
an error.

In big order, fields consume each byte from its most significant bit to its
least significant bit. The first consumed bit is the value's most significant
bit. In little order, fields consume each byte from its least significant bit
to its most significant bit. The first consumed bit is the value's least
significant bit. Both rules continue across byte boundaries.

For the values `5` in three bits, `303` in nine bits and `-7` in five signed
bits, the independent wire fixtures are:

| Bit order | Wire bytes in hexadecimal |
| --- | --- |
| Big | `b2 fc 80` |
| Little | `7d 99 01` |

Arrays and nested records continue the surrounding bit stream. They add no
automatic padding merely because an array or record begins or ends. A byte
field, explicit byte alignment, seek, bounded-region boundary or change of
bit order ends the current partial byte. Reading discards unused bits;
writing leaves those bits zero.

For example, a big-order three-bit value followed by a little-order three-bit
value occupies two bytes. A little-order three-bit value followed by a
little-order five-bit value occupies one byte.

## Signed values and overflow

An unsigned width `n` accepts `0..(2**n - 1)`. A signed width `n` accepts
`-(2**(n - 1))..(2**(n - 1) - 1)`. Signed fields use two's complement.
One-bit signed fields are supported and represent `-1` or `0`.

The overflow contract is the same as for byte-aligned integer fields:

| Policy | Behavior |
| --- | --- |
| `:raise` | Default; reject an out-of-range assignment with `RangeError` |
| `:wrap` | Reduce modulo `2**n`, then interpret the signed bit if applicable |
| `:saturate` | Clamp to the nearest representable endpoint |

The record's `overflow` default is inherited unless a field overrides it.
Normalization applies to assignment, initial/computed values, cached getters,
snapshots and edited array elements. A changed dynamic width rechecks retained
values under the selected policy. This keeps the value exposed to callers in
agreement with the value written to the wire.

```ruby
BinData::Bit3.new(13, :overflow => :wrap).snapshot      # => 5
BinData::Sbit3.new(6, :overflow => :wrap).snapshot      # => -2
BinData::Sbit3.new(6, :overflow => :saturate).snapshot  # => 3
```

Inputs must be Integers. Booleans and floating point values are not silently
converted to bit values.

## Direct bounded cursor operations

`Reader#read_bits(nbits, order = :big)` returns an unsigned Integer.
`Writer#write_bits(value, nbits, order = :big)` accepts an in-range unsigned
Integer and returns the number of bits written. Signed interpretation and
overflow policy belong to the bit type descriptor.

Both cursors expose `bit_offset`, the number of consumed/filled positions in
the current byte, from zero through seven. At a byte boundary it is zero.
`align_byte` returns the cursor after discarding unread bits or zero padding
unwritten bits. Compatibility aliases are available:

| Operation | Alias |
| --- | --- |
| `Reader#read_bits` | `readbits` |
| `Reader#align_byte` | `reset_read_bits` |
| `Writer#write_bits` | `writebits` |
| `Writer#align_byte` | `flushbits`, `flush` |

Byte `offset` counts every byte touched, including the byte holding a partial
bit field. `remaining` counts untouched whole bytes in the region. A writer
reserves and zero-initializes a byte as soon as its first bit is written;
later bits in the same byte fill that reservation. Consequently a one-byte
budget permits a three-bit field followed by a five-bit field, and the byte
is charged exactly once.

`Reader#eof?` also describes the whole-byte cursor. It can be true while bits
remain buffered from the final byte, and those bits can still be read.
Use a known element count or an explicit bit length for packed bit arrays;
byte EOF alone cannot distinguish final padding bits from meaningful values.

`Writer#bytes` finishes the current partial byte before returning a detached
copy of the output. Writing more bits after calling `bytes` begins a new
byte. `Reader#read`, `Reader#skip` and `Writer#write` align even when their
requested byte length is zero. A successful seek also aligns, including a
seek to the current byte offset; a no-op seek does not spend the seek budget.

A child region always starts and ends at a byte boundary. Its partial final
byte belongs entirely to that region. Finishing it never writes into or
reads from the next region. `finish(exact: true)` accepts a partial final
byte once every byte of the region has been touched. `finish(exact: false)`
also consumes/pads any remaining whole bytes. Closing a child releases it at
the current touched-byte offset.

Requested widths, required new bytes and known region boundaries are checked
before bit I/O begins. A rejected request leaves the existing partial byte
available for a smaller retry. A forward-only stream can still end during a
request whose declared bound was larger than its actual content; bytes that
were really read remain charged to the shared budget.

## Upstream compatibility

The packing and alignment behavior follows the pinned upstream BinData 3.0.1
implementation in [`bits.rb`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/bits.rb)
and [`io.rb`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/io.rb):
unsigned/signed values, dynamic `nbits`, big/little bit order, cross-byte
packing, byte-operation alignment, order-switch alignment and zero padding
of the last output byte.

Intentional differences are explicit overflow policies with strict rejection
by default, a bounded maximum width, integer-only input, support for signed
one-bit values and explicit `be` aliases. Upstream defaults to saturation, accepts
boolean-like assignments to its fixed unsigned one-bit type, rejects its
fixed signed one-bit class, and uses fractional byte sizes internally to
track bit alignment. Public standalone `num_bytes` reports the padded whole
byte count in both implementations. This library's cursor limits and region
ownership rules also apply to every bit operation.
