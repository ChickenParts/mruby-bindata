# Type names, parameters, and endian variants

The same descriptor factory resolves named types in record fields, inline
structs, arrays, choices, primitives, buffers, sections, and delayed values.
Descriptors remain immutable; each value owns its mutable state.

## Automatic names and explicit search

Named `Record`, `Struct`, `Scalar`, `Primitive`, and `Choice` subclasses register
automatically. Camel case and acronym boundaries become underscores, and Ruby
namespace separators become underscores:

| Ruby class | Full registry name |
| --- | --- |
| `Point` | `point` |
| `HTTPHeader` | `http_header` |
| `Format::Entry` | `format_entry` |
| `Format::EntryBe` | `format_entry_be` |

`SomeType.bindata_name` returns that name as a Symbol. Anonymous classes work
directly as type arguments. A class created with `Class.new` and subsequently
assigned to a constant is discovered at the next registry lookup.

```ruby
module Format
  class Entry < BinData::Record
    uint16be :identifier
  end

  class Directory < BinData::Record
    entry :head
    array :entries, type: :entry, initial_length: 2
  end
end

class Container < BinData::Record
  search_namespace Format
  entry :contents
end
```

Lookup uses these rules:

1. Builtin names retain their builtin meaning. A class named
   `Format::Uint8` is available as `format_uint8`; it cannot replace `uint8`.
2. Within a namespace, the exact name wins over a generated endian suffix.
   When the schema supplies a byte order, lookup can also select `name_be` or
   `name_le`. Named builtin integer suffixes remain `uint16be` and `uint16le`.
3. Lookup considers the schema's namespace, then its enclosing namespaces,
   then the root namespace. At each level it considers `search_namespace`
   entries in declaration order after the current namespace itself.
4. `search_prefix` tries the declared prefixes in order. It searches the
   corresponding namespace candidates first, then accepts a unique matching
   prefixed short name elsewhere in the registry. Ambiguous matches raise
   `SchemaError` instead of depending on class load order.

There is no unqualified global leaf-name fallback. Two namespaces can each
declare an `Entry`; code selects one through its namespace, a full registry
name, or an explicit search declaration. Namespace and prefix hints propagate
through inline compounds and descriptor-based array elements.

`search_namespace` and `search_prefix` accept Symbols, Strings, named modules,
or arrays of those values. Repeated declarations append unique entries. A
namespace starting with `::` is absolute. Set search hints before the fields
that use them. Like other schema declarations, they become immutable after
the schema is used.

### Registry operations and collisions

`BinData.register(:alias_name, SomeClass)` creates an explicit alias. It also
accepts configured Record or Scalar prototypes. A prototype preserves its
configuration while new field values receive independent state. Prepared
descriptors and prototypes reject additional type options; configure them
before passing them to the factory.

`BinData.lookup(:name, namespace: 'Format', endian: :little)` returns the
registered class or prototype, or `nil`. The upstream-shaped registry API is
also available:

```ruby
BinData::RegisteredClasses.lookup('Format', :entry)
BinData::RegisteredClasses.lookup('', :entry, search_namespace: ['Format'])

registry = BinData::Registry.new
registry.register('Example', :entry, Format::Entry)
registry.lookup('Example', :entry)
registry.unregister('Example', :entry)
```

`Registry#lookup` raises `UnRegisteredTypeError` when no type resolves.
Registration normalizes names before checking collisions. Registering the
same object under the same name is harmless; a different object raises
`SchemaError`. Existing entries are never silently replaced. Independent
registries contain only their explicitly registered types.

## Parameter declarations and expressions

Records and scalar subclasses support `mandatory_parameters`,
`optional_parameters`, `default_parameters`, and
`mutually_exclusive_parameters`. The singular declaration aliases are also
available. Parameter names must be Symbols and cannot shadow expression
methods such as `parent`, `index`, or `eval_parameter`.

```ruby
class SizedText < BinData::String
  optional_parameter :length, :read_length
  mutually_exclusive_parameters :length, :read_length
end

class ScaledText < BinData::Record
  mandatory_parameter :units
  default_parameter scale: 2, width: -> { units * scale }
  string :text, length: :width
end

text = ScaledText.new({text: 'abcd'}, units: 2)
text.eval_parameter(:width)            # => 4
text.eval_parameter(:width, scale: 3)  # => 6; leaves stored parameters intact
```

An exclusion group rejects every pair of simultaneously present parameters.
Defaults count as present. Declarations and defaults inherit without changing
the parent class. `accepted_parameters` exposes a controlled declaration and
inspection view with `mandatory`, `optional`, `default`, `mutually_exclusive`,
and `all` methods. Returned collections are immutable, and declaration through
the view follows the same schema locking rules as the class methods.

`has_parameter?` tests presence, `get_parameter` returns the unevaluated input,
and `eval_parameter` evaluates it. A declared but absent optional parameter
evaluates to `nil`; an undeclared name raises `SchemaError`. Evaluation
overrides are local to the call. They do not replace defaults, mutate the
record, or persist after a failed expression.

Expressions can be Symbols, Procs, bound Methods, or UnboundMethods:

| Expression | Evaluation receiver |
| --- | --- |
| Symbol | The existing parameter/field/helper lookup scope |
| Proc | The current record, scalar, or element scope through `instance_exec` |
| Method | The method's original bound receiver |
| UnboundMethod | The nearest compatible object in the current scope and its parent chain |

An UnboundMethod without a compatible receiver raises `SchemaError` when
evaluated. Parent traversal is bounded and cycle checked. The gem declares
the `mruby-method` dependency so the two Method forms are available in the
supported mruby builds. Bound methods do not lose their receiver when nested
inside arrays or compound types.

Existing expression conventions are unchanged: default parameter expressions
use the value's own scope; supplied expressions use its containing scope when
it has a parent. Assertions receive the exposed value as an argument. Array
termination predicates use their documented element/index/array scope.
UnboundMethod binding and value-argument assertions are deliberate local
semantics; upstream's evaluator does not reliably support the same unbound
method invocation, and upstream assertion callbacks use a different scope.

## Generate both byte orders

Declare `endian :big_and_little` before any fields to create a template with
two concrete sibling constants:

```ruby
module Format
  class Header < BinData::Record
    endian :big_and_little
    uint16 :identifier
    uint32 :size
    uint16le :fixed_little
  end
end

big = Format::HeaderBe.new(identifier: 0x1234, size: 2, fixed_little: 3)
little = Format::HeaderLe.new(identifier: 0x1234, size: 2, fixed_little: 3)

Format::Header.new({identifier: 0x1234}, endian: :little)
Format::Header.read(bytes, endian: :big)
Format::Header.endian_variant(:little)  # => Format::HeaderLe
```

The template requires an explicit byte order when instantiated directly. It
is not registered under its unsuffixed name; its generated `header_be` and
`header_le` types are registered. A schema with `endian :little` can resolve
`header :details`, or use the template class as a record/array type, to select
the little endian variant. `search_namespace` and `search_prefix` participate
in the same selection.

Fields without an explicit byte order follow their variant. Explicit types
such as `uint16le` retain their order in both variants. Inline structs, array
elements, and choices receive the corresponding defaults. Subclassing a
template generates another Be/Le pair with fields copied from the matching
parent variant. User helper methods inherit from the template class.

Generated names are checked before either constant is published. Existing
constants or normalized registry collisions raise `SchemaError`; nothing is
overwritten. A generated variant has a fixed order. Using a variant locks the
shared declaration schema against later mutation. Anonymous dual endian
templates work through `endian_variant` or constructor dispatch; after a late
constant assignment, registry lookup or `endian_variant` publishes their
named variants.

The local tests cover namespace collisions, excluded parameter pairs,
Method forms, literal byte vectors, inheritance, and independent values. The
pinned BinData 3.0.1 differential cases separately compare the common
automatic naming, namespace/prefix search, bound expressions, and generated
endian behavior.
