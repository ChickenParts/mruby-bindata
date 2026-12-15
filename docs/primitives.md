# Custom primitive types

`BinData::Primitive` defines a scalar value using ordinary binary fields and
`get`/`set` methods. `BinData::BasePrimitive` defines a scalar directly with Ruby
read and write hooks. Both can be used as standalone objects, record fields,
array elements, or children of a bounded buffer.

Record getters and arrays continue to contain ordinary Ruby values. A custom
string field returns a Ruby `String`, for example. The codec objects and a
`Primitive`'s private wire record are implementation details of serialization.

## A record-backed Pascal string

```ruby
class PascalString < BinData::Primitive
  uint8 :byte_count, value: -> { data.bytesize }
  string :data, read_length: :byte_count

  private

  def get
    data
  end

  def set(value)
    self.data = value
  end
end

text = PascalString.new("hello")
text.value                         # => "hello"
text.to_binary_s                   # => "\x05hello"
text.num_bytes                     # => 6
PascalString.read_exact("\x02hi").value # => "hi"
```

`get` converts the private wire fields into the scalar value. `set` converts a
scalar value into those fields. Assignment calls `set`, then `get`, so a type
that rounds or otherwise normalizes its input exposes its normalized value.
Writing calls `set` again before serializing the fields. Reading decodes the
fields and calls `get`. A standalone object retains its private fields between
operations. For use inside records or arrays, the scalar value should contain
everything needed to reproduce the format: those descriptors create private
codec instances for their operations. Use a `Record` when separate wire
components need to remain individually preserved and accessible.

All of the record field DSL is available, including explicit endian and
overflow policies, nested types, and computed fields. The example's length
prefix is computed from its data; a string longer than 255 bytes fails the
`uint8` range check. The string payload itself has a length constraint while
reading and uses its actual byte length while writing.

## Fixed point with a declared parameter

```ruby
class FixedPoint < BinData::Primitive
  default_parameter scale: 100
  int16le :encoded

  private

  def get
    encoded.to_f / eval_parameter(:scale)
  end

  def set(value)
    self.encoded = (value * eval_parameter(:scale)).round
  end
end

FixedPoint.new(1.25).to_binary_s             # => "\x7d\x00"
FixedPoint.new(1.5, scale: 10).to_binary_s    # => "\x0f\x00"
```

Use `mandatory_parameter :name` when a parameter is required,
`optional_parameter :name` for an optional parameter without a default, and
`default_parameter name: expression` for a default. Their plural forms are also
available. Declarations are inherited. An unknown option or a missing mandatory
parameter raises `BinData::SchemaError`; a parameter's semantic validity remains
the responsibility of the custom type.

`eval_parameter(:name)` evaluates a declared parameter when it is needed.
Expressions can be literals, Symbols, Procs, Methods or UnboundMethods; see
[callable binding rules](registry_and_parameters.md). Supplied expressions are
evaluated in the containing object when bound; declared defaults are evaluated
on the custom object. A standalone object evaluates supplied expressions on
itself. This lets a field pass `scale: :scale` to refer to an earlier field while
a custom default can call one of the custom type's helper methods. `parent` and
`index` are available for explicit context access. Parameter evaluation is lazy,
and cyclic parameter references raise `BinData::SchemaError`.

Declare parameters used in a `Primitive`'s private fields as well. For example,
`mandatory_parameter :width` followed by `string :data, length: :width` uses the
same parameter as `eval_parameter(:width)` in `get` or `set`.

## A custom unsigned base-128 integer

`BasePrimitive` supplies the standalone lifecycle and delegates the wire format
to three private methods:

```ruby
class VarUInt < BinData::BasePrimitive
  default_parameter max_octets: 10

  private

  def sensible_default
    0
  end

  def read_and_return_value(io)
    result, shift, count = 0, 0, 0
    loop do
      byte = io.readbytes(1).getbyte(0)
      result |= (byte & 127) << shift
      count += 1
      return result if byte < 128
      if count >= eval_parameter(:max_octets)
        raise BinData::DecodeError, "varint is too long"
      end
      shift += 7
    end
  end

  def value_to_binary_string(value)
    unless value.is_a?(::Integer) && value >= 0
      raise TypeError, "varint requires a nonnegative Integer"
    end
    bytes = "".b
    loop do
      byte = value & 127
      value >>= 7
      byte |= 128 if value > 0
      bytes << byte.chr
      if bytes.bytesize > eval_parameter(:max_octets)
        raise BinData::EncodeError, "varint is too long"
      end
      return bytes unless value > 0
    end
  end
end

VarUInt.new(300).to_binary_s                  # => "\xac\x02"
VarUInt.read_exact("\xe5\x8e\x26").value     # => 624485
```

This example has an explicit encoding-length limit as well as the operation's
shared byte limit. It illustrates a custom format; the library does not impose
a canonical-varint rule or an unsigned-64-bit rule on user-defined hooks.

`sensible_default` returns the value for an unassigned object without an
`initial_value` or a computed `value`. `read_and_return_value` returns the decoded
Ruby value. `value_to_binary_string` must return a Ruby `String`; returning
another type raises `BinData::EncodeError`. `nil` is not a valid primitive value.
Use `::String` and `::Integer` in custom type checks to distinguish Ruby classes
from the namespaced standalone binary types.

## Reusing custom types

```ruby
BinData.register(:var_uint, VarUInt)

class Packet < BinData::Record
  uint8 :scale
  field FixedPoint, :reading, scale: :scale
  array :names, type: PascalString, initial_length: 2
  array :counters, type: [:var_uint, { max_octets: 5 }], initial_length: 3
end

packet = Packet.new(
  scale: 10,
  reading: 1.5,
  names: ["A", "BC"],
  counters: [0, 128, 300]
)
packet.names     # => ["A", "BC"]
packet.reading   # => 1.5
```

A class may be passed directly to `field` or `type`. Register it explicitly to
use a symbolic type or a named record DSL method. Parameterized array types use
the same `[type, options]` form as built-in types. Lambdas passed to array element
types can use the current zero-based `index`; enclosing record fields remain
available through the element's evaluation scope.

The standalone API is the same for both custom forms: `new(value, parameters)`,
`assign`, `value`, `value=`, `snapshot`, `clear`, `clear?`, `read`, `read_exact`,
`to_binary_s`, `to_hex`, `num_bytes`, `write`, and `write_direct`. A parameters Hash can be passed by itself
when no value is supplied. `initial_value`, computed `value`, and `assert` use
the library's scalar rules. In particular, a computed value is read-only and a
decoded computed value must match the expected value. String snapshots are
detached copies. Failed reads preserve both the previous scalar value and a
`Primitive`'s previous private wire fields; they do not rewind the input stream.

Custom assertions accept a one-argument lambda such as `->(v) { v < 5 }` or a
zero-argument expression. A declared default assertion can refer to `value` and
the custom object's helpers. Returning `true` accepts the value; returning
`false` or `nil` rejects it; another return value is compared with the current
scalar value, following the upstream custom-primitive assertion convention.

Standalone custom objects delegate ordinary value methods, so a numeric custom
object supports `object + 2`. It also exposes Ruby's `coerce` protocol explicitly.
Some mruby builds do not call that protocol for `2 + object`; use `2 +
object.value` or `object.to_i` when the raw number must appear on the left.

## Bounded custom I/O

The object passed to `read_and_return_value` wraps the existing bounded reader.
It does not expose the original stream or methods that replace its limits.

| Method | Behavior |
| --- | --- |
| `readbytes(n)` or `read(n)` | Reads exactly `n` bytes, accumulating short stream reads. |
| `read_all_bytes` or `read` without a count | Reads the remaining known region. Unknown stream bounds raise `CapabilityError`. |
| `skipbytes(n)` | Consumes bytes, checking that they exist and charging their byte budget. |
| `num_bytes_remaining` or `remaining` | Returns bytes remaining in the current known region. |
| `offset` | Returns the cursor's offset relative to the current region. |
| `seek_to_abs_offset(n)` or `seek(n, origin)` | Seeks within the bounded cursor and charges the shared seek budget. |
| `readbits(n, endian)` | Reads an unsigned packed bit field with the shared bit cursor. |
| `reset_read_bits` | Discards unread bits in the current byte. |
| `bit_offset`, `bounded?`, `seekable?`, `eof?` | Report cursor state; determining EOF on an unbounded stream may require a capability the source does not provide. |

A surrounding `buffer` constrains a hook to that region, including seeking and
reading all remaining bytes. Byte operations align the bit cursor according to
the normal reader rules. Nested custom fields, arrays, private wire records, and
buffer regions use the same operation limits. Reread bytes count again, and
custom output is checked against the byte budget before it reaches the writer.

The default `num_bytes` obtains the actual serialized length using the same
write path and limits as `to_binary_s`. A custom class can override the
protected `do_num_bytes` hook when it can compute its size without encoding.
The result must be finite and nonnegative, is rounded upward to a whole byte,
and is checked against `max_bytes`. An override affects standalone size queries;
the writer always checks actual emitted bytes, so reporting a smaller size
cannot bypass output limits. Record serialization measures its actual wire
output rather than summing potentially inaccurate child estimates.

Both custom forms also support `initialize_shared_instance`,
`initialize_instance`, and prototype `object.new(value = nil, parent = nil)`.
Call `super` from lifecycle overrides. Shared setup runs for class construction;
`clear` and prototype construction run per-instance initialization. A Primitive's
private record storage is reset with its value. Successful custom reads retain
hook instance state as well as private wire fields; failed reads restore the
previous state. See [data-object lifecycle](value-lifecycle.md) for callbacks,
prototype schemas, and wrapper APIs.

Custom Ruby hook code is trusted application code: the library bounds cursor
operations and emitted bytes, but cannot bound a hook's own loop iterations or
temporary allocations. Hooks should express their own format-specific bounds
where needed and derive their output from the value and declared parameters.

## Upstream relationship

The three low-level hooks and the record-backed `get`/`set` design follow
[upstream `BasePrimitive`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/base_primitive.rb)
and
[upstream `Primitive`](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/primitive.rb)
at the pinned BinData 3.0.1 oracle revision.

This implementation uses strict type registration, declared parameters,
ordinary Ruby record field values, immutable descriptors, and bounded I/O.
Upstream's argument-processor/plugin classes and internal `Framework#do_read`
and `do_write` protocol are represented here by descriptors and the documented
BasePrimitive/Primitive codec hooks. They are not separate extension points.
Hook errors use this library's error classes; truncated input raises
`BinData::TruncatedError`. Computed values remain read-only, and size estimates
never replace the actual bounds checked during serialization.
