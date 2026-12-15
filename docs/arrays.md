# Arrays

An array uses one element descriptor for every entry. Its elements can be
integers, bitfields, strings, reusable records, inline structs, choices, custom
primitives, or other arrays. Record array getters return ordinary Ruby Arrays;
their nested records remain mutable typed values. Snapshots detach their
contents using the same rules as other compound fields.

See [standalone arrays and compact byte arrays](array-values.md) for
`BinData::Array`, `BinData::Uint8Array`, collection operations, and storage
behavior.

## Fixed counts and empty defaults

`initial_length` determines how many defaults to construct and how many
elements to read. It accepts a nonnegative Integer, a parameter or earlier
field Symbol, or a supported callable:

```ruby
class Samples < BinData::Record
  uint8 :count
  array :values, :type => :uint16be, :initial_length => :count
end

samples = Samples.new(:count => 2, :values => [0x1234, 0x5678])
samples.to_binary_s # "\x02\x12\x34\x56\x78"
```

Fixed counts are strict on output by default: an assigned array with a
different length raises `BinData::EncodeError`. This catches stale count
fields before a malformed record is emitted. To opt into upstream's ability
to resize an array independently of its declared initial count, pass
`:strict_length => false`:

```ruby
array :values, :type => :uint8,
               :initial_length => 2, :strict_length => false
```

That option changes output length checking only. Reads still consume exactly
two elements, and unassigned defaults still contain two independent default
values. A format with a count field should keep that field consistent with the
assigned array. `strict_length` must be a boolean and requires
`initial_length`.

An array with only `:type` starts empty and reads zero elements. It can be
assigned or explicitly extended and then serialized at its actual length.
This construction mode matches upstream's default-empty behavior; it does
not make the input self-describing.

## Predicate termination

`read_until` accepts a Proc, Method or UnboundMethod evaluated after each complete element. The matching
element is included in the result:

```ruby
class Labels < BinData::Record
  array :values, :type => :stringz,
                :read_until => lambda { element.empty? }
  uint8 :trailer
end

labels = Labels.read_exact("one\x00two\x00\x00\x07")
labels.values  # ["one", "two", ""]
labels.trailer # 7
```

The predicate can use these names:

| Name | Value |
| --- | --- |
| `element` | The element just read, with choices exposing their selected value |
| `index` | Its zero-based index within this array |
| `array` | The array prefix through this element, including this element |
| `parent` | The containing evaluation scope |

Containing fields and parameters are also available by name. A predicate such
as `lambda { array.length == count }` sees the growing prefix. In a nested
array, `index` belongs to the inner array, while `parent.index` can identify
the containing array element. Element-type parameters continue to use their
own ordinary element scope.

The predicate should only inspect values and should give the same answer
when reading and writing. Writing evaluates it against the same growing
prefix and requires it to match exactly the final element. Empty arrays,
missing terminators, and elements after an earlier terminator raise
`BinData::EncodeError`. This deliberately goes beyond upstream's
write behavior: output must describe one complete terminated sequence.
Terminators are never added automatically.

EOF before a required terminator raises `BinData::TruncatedError`. A partial
element also fails; neither is converted into a successful shorter array.
Other element errors and source errors propagate.

## Reading to EOF

Use `:read_until => :eof` when the enclosing source or bounded region defines
the array's end:

```ruby
class Words < BinData::Record
  array :values, :type => :uint16le, :read_until => :eof
end

Words.read_exact("\x34\x12\x78\x56").values # [0x1234, 0x5678]
Words.read_exact("").values                 # []
Words.read_exact("\x34\x12\x78")           # raises BinData::TruncatedError
```

Clean EOF before the next element succeeds. EOF partway through an integer,
record, string terminator, custom primitive, or bitfield raises
`BinData::TruncatedError`. Unlike upstream's EOF loop, this implementation
does not discard a partially read final element or swallow I/O errors.

A `buffer` gives an EOF array a boundary before later fields:

```ruby
buffer :values, :length => 4,
  :type => [:array, { :type => :uint16le, :read_until => :eof }]
uint8 :trailer
```

Unknown-length blocking sources also work. EOF detection uses at most one
byte of lookahead; short reads are filled normally, and a buffered byte is
charged only once to the byte budget. An unknown-length source needs one byte
of budget headroom for the final EOF probe, or an explicit Reader bound.
Known bounds do not need that probing headroom.

### EOF and packed bits

EOF checks account for bits left in the current byte. An EOF `bit1` array uses
all eight bits of its final byte, including any bits a producer considered
padding. An EOF `bit3` array rejects a source ending with one or two remaining
bits. Use a fixed count or predicate when the format describes a shorter
meaningful bit sequence.

EOF array output must end on a complete byte boundary. A final partial byte
raises `BinData::EncodeError`: padding it would either add apparent elements
or produce a truncated final element when read back. This includes an empty
EOF array immediately after an unaligned packed header.

After a packed header, explicitly discard padding before an EOF array of
byte-oriented elements:

```ruby
bit3 :flags
array :values, :type => :uint16be, :read_until => :eof, :byte_align => 1
```

The common `byte_align` option or an earlier `resume_byte_alignment`
declaration expresses that boundary. General arrays do not guess whether a
compound element begins with bytes or bits.

## Limits and progress

All modes use the operation's shared byte, depth, per-array length, and
cumulative element limits. Unbounded modes reserve one element before
constructing or reading it. Nested arrays share the same cumulative budget,
including terminating elements, and reaching exactly a limit is allowed when
the sequence has ended.

Unbounded iterations must advance the bit position. A zero-length string,
empty record, or other element that makes no forward progress raises an error
instead of looping. A predicate that immediately accepts a zero-byte element
is allowed, because it ends the sequence. Fixed-count arrays may contain
zero-byte elements because the declared count bounds their work.

`initial_length` and `read_until` are mutually exclusive. `read_until` accepts
a supported callable or `:eof`; an omitted read mode means the default-empty mode.
See [binary I/O](io.md), [bitfields](bitfields.md), and
[compound declarations](compounds.md) for the contained types and cursor rules.
