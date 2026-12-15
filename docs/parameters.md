# Parameters, parents and array indices

Records, standalone scalar subclasses, choices and custom primitives share a
lazy parameter evaluator. Parameters describe a type's configuration; named
record fields describe values on the wire. A name cannot serve both purposes
in the same record schema.

## Declaring parameters

```ruby
class TextBlock < BinData::Record
  mandatory_parameter :width
  optional_parameter :description
  default_parameter :fill => 0

  string :text, :length => :width
end

block = TextBlock.new({:text => 'abc'}, :width => 3)
block.to_binary_s                       # "abc"
block.eval_parameter(:width)            # 3
block.eval_parameter(:description)      # nil
block.has_parameter?(:description)      # false
```

The plural `mandatory_parameters`, `optional_parameters` and
`default_parameters` spellings are aliases. Names must be Symbols. A missing
mandatory parameter raises `SchemaError` before the value is used. An optional
parameter without a supplied value evaluates to `nil`. Defaults can be
overridden by supplied parameters.

Declarations are inherited independently. A child can override a default
without changing its parent's default. Schemas lock when first used; changing
their fields or parameter declarations afterward raises `SchemaError`.
Descriptors reject undeclared custom options rather than silently ignoring a
misspelling. The custom type still decides what values its parameters accept.

For Record classes, the first constructor argument is the values Hash and the
second is the parameter Hash. Class reading can take both parameters and limits:

```ruby
TextBlock.read_exact('abc', {:width => 3}, {:max_bytes => 3})
TextBlock.read_exact('abc', :width => 3, :max_bytes => 3)
```

With only a second argument, known parameter names go to the record and other
keys go to the operation's limit validation. The existing
`Record.read(bytes, max_bytes: ...)` form remains valid. Use the explicit third
argument if a custom parameter name also names an operation limit. Instance
`read` and `read_exact` retain the instance's parameter configuration and accept
only operation limits.

## Supplied expressions and class defaults

An expression can be a literal, a Symbol, a Proc, a Method or an UnboundMethod.
See [callable binding rules](registry_and_parameters.md) for bound receivers
and compatible unbound scopes. It is evaluated when the
type needs it; a changing parent field is not cached as a stale parameter value.

```ruby
class Frame < BinData::Record
  uint8 :text_length
  record :payload, :type => TextBlock, :width => :text_length
end

frame = Frame.new(:text_length => 2, :payload => {:text => 'hi'})
frame.to_binary_s                       # "\x02hi"
frame.payload.eval_parameter(:width)    # 2
```

Expressions supplied at a field declaration evaluate in its containing object.
In this example, `:text_length` resolves in `Frame`. Class-declared defaults
evaluate in the custom object's own scope, where its other parameters and
helper methods are available. A standalone unbound object evaluates supplied
expressions on itself.

This distinction also applies to standard options on a parameterized scalar
subclass. Adding a class default does not change the meaning of a field's
supplied `length:`, `nbits:`, `initial_value:`, or other evaluated option.

```ruby
class SizedText < BinData::String
  mandatory_parameter :width
  default_parameter :length => :width
end

SizedText.new('abc', :width => 3).to_binary_s # "abc"
```

Inside a parameter expression, an unqualified declared parameter name is
resolved before a helper method. Other Symbols can resolve fields or methods
and then continue through parent contexts. `eval_parameter(:name)` explicitly
evaluates a declared parameter; `get_parameter(:name)` returns its raw
expression. `evaluate_parameter(expression)` evaluates an arbitrary expression
using the same rules.

`parent` identifies the containing object or array-element scope. Nested
records are rebound after transactional reads and copies, so parent references
continue to follow the receiving record.

## Array indices

Array elements receive an independent zero-based `index`:

```ruby
class Labels < BinData::Record
  array :text,
        :initial_length => 3,
        :type => [:string, {:length => lambda { index + 1 }}]
end

Labels.new(:text => ['a', 'bc', 'def']).to_binary_s # "abcdef"
```

Arrays remain ordinary Ruby Arrays. An internal element scope supplies the
index and delegates enclosing field/parameter access; it does not change the
record's own index while iterating. A Record used as an array element exposes
the same index through its `index` method. Its `parent` is the element scope,
and `parent.parent` is the containing record. Nested array scopes preserve the
outer index through `parent.index`.

Deferred assertions retain the original element scope. An assertion checked
after the enclosing record finishes decoding therefore still sees the correct
index. Sentinel predicates also expose `element` and the growing `array`
prefix; see [array read modes](arrays.md).

## Validation and limits

Symbols naming later fields in the same wire layout are rejected for lengths,
bit widths, conditions and selections. Proc bodies cannot be checked statically;
accessing a field before it has been decoded raises `DecodeError`. Symbols
referring to external parent fields are checked when their bound value is
needed. Standalone scalar size expressions with no resolvable owner fail at
construction.

Cyclic parameter evaluation and recursive helper-method resolution raise
`SchemaError`. Value/default cycles also fail clearly. Array materialization,
compound default copies and snapshots retain the operation's remaining
element/depth limits. Mutable Array, Hash and String defaults are copied, and
snapshots detach nested mutable values.

Schemas, hooks and Procs are trusted application code. Resource budgets bound
library-controlled traversal and I/O; they do not sandbox arbitrary Ruby code.

## Remaining upstream differences

Automatic names, namespace/prefix lookup, mutually exclusive declarations and
Method/UnboundMethod expressions are implemented; see [registry and
parameters](registry_and_parameters.md) for the complete search/evaluation
contract. Unknown application parameters require declarations and ambiguous
lookup fails. Ordinary scalar record getters and general arrays retain their
Ruby representation rather than the complete upstream typed object graph.
See the [compatibility inventory](upstream-inventory.md).

The parameter names and lazy-evaluation behavior were audited against upstream
BinData 3.0.1's [parameter declarations](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/params.rb)
and [lazy evaluator](https://github.com/dmendel/bindata/blob/055151897d52e94f8b703d91df3cacd0bdeba7a1/lib/bindata/lazy.rb).
