# Zoi Validation

This guide shows which operation to use for external input, for new stored state, and for values you already store. It also shows how to control undeclared fields and read validation failures.

Use [Zoi](https://hexdocs.pm/zoi) directly to declare schemas and parse external input. Actions, Signals, Agents, and codecs share these schema values.

## Choose the operation

The same schema can serve three steps in a value's life. Each step has a different policy.

| Function | Use it for | Can it convert values? | Defaults | Success |
| --- | --- | --- | --- | --- |
| `Zoi.parse/3` | External input | Yes | Added, not validated | `{:ok, value}` |
| `Jido.Schema.initialize/2` | New stored state | No | Added and validated | `{:ok, value}` |
| `Jido.Schema.validate/2` | A value you already store | No | Not added | `:ok` |

```elixir
schema =
  Zoi.object(%{
    invoice_number: Zoi.string() |> Zoi.min(1),
    attempts: Zoi.integer() |> Zoi.default(0)
  }, unrecognized_keys: :preserve)

{:ok, %{invoice_number: "INV-7", attempts: 0}} = Zoi.parse(schema, %{invoice_number: "INV-7"})
{:ok, %{invoice_number: "INV-7", attempts: 0}} = Jido.Schema.initialize(schema, %{invoice_number: "INV-7"})

:ok = Jido.Schema.validate(schema, %{invoice_number: "INV-7", attempts: 3})

{:error, [%{code: :required, path: [:attempts]}]} =
  Jido.Schema.validate(schema, %{invoice_number: "INV-7"})
```

The last call fails because `Jido.Schema.validate/2` checks the value as it stands. A field with a default is still part of a complete stored value.

### Conversion stops at the input boundary

`Zoi.parse/3` runs coercion and transforms. Use it when the value comes from outside your system.

```elixir
{:ok, 42} = Zoi.parse(Zoi.integer(coerce: true), "42")
{:ok, "INV-7"} = Zoi.parse(Zoi.string() |> Zoi.transform(&String.trim/1), "  INV-7 ")
```

`Jido.Schema.initialize/2` and `Jido.Schema.validate/2` reject those schemas before they read the value. The error code is `:joi_invalid_stored_schema`.

```elixir
{:error, [error]} = Jido.Schema.validate(Zoi.integer(coerce: true), 42)
:joi_invalid_stored_schema = Jido.Schema.error_code(error)
"stored schemas cannot coerce values" = Jido.Schema.error_message(error)
```

### Defaults are checked only at initialization

`Zoi.parse/3` inserts a default without validating it. `Jido.Schema.initialize/2` validates the default against its field.

```elixir
wrong_default = Zoi.object(%{currency: Zoi.string() |> Zoi.default(:usd)}, unrecognized_keys: :preserve)

{:ok, %{currency: :usd}} = Zoi.parse(wrong_default, %{})
{:error, [%{code: :invalid_type, path: [:currency]}]} = Jido.Schema.initialize(wrong_default, %{})
```

## Write a stored schema

`Jido.Schema.validate_stored_schema/1` reports whether a schema is safe for stored values. `Jido.Schema.initialize/2` and `Jido.Schema.validate/2` run the same check. A stored schema cannot contain:

- coercion, such as `Zoi.integer(coerce: true)`
- `Zoi.transform/2` effects
- `Zoi.codec/3`, `Zoi.lazy/1`, or `Zoi.string_boolean/0`
- the `unrecognized_keys: :strip` policy
- array prefix items or map pattern properties
- anonymous functions, including an anonymous `Zoi.refine/2` function

To add a custom rule to a stored schema, pass `Zoi.refine/2` a `{module, function, args}` tuple. The function receives the value and an options list, then returns `:ok` or `{:error, message}`.

```elixir
defmodule SchemaGuide.InvoiceRules do
  def positive(cents, _opts) when cents > 0, do: :ok
  def positive(_cents, _opts), do: {:error, "must be positive"}
end

total = Zoi.integer() |> Zoi.refine({SchemaGuide.InvoiceRules, :positive, []})

:ok = Jido.Schema.validate_stored_schema(total)
:ok = Jido.Schema.validate(total, 500)
{:error, [%{code: :custom, message: "must be positive"}]} = Jido.Schema.validate(total, -5)

{:error, "anonymous functions are not supported" <> _path} =
  Jido.Schema.validate_stored_schema(Zoi.integer() |> Zoi.refine(fn _cents -> :ok end))
```

If a custom rule returns a changed value, `Jido.Schema.validate/2` fails with the code `:joi_changed_value`. `Jido.Schema.changed_value?/1` tests one error for that code.

## Control undeclared fields

Zoi discards undeclared fields in field-based schemas by default. Use `unrecognized_keys: :error` for typed commands and `:preserve` for events that allow extra fields. Use `Zoi.map()` to accept a map with arbitrary fields.

```elixir
fields = %{invoice_number: Zoi.string()}
input = %{invoice_number: "INV-7", source: "import"}

{:ok, ^input} = Zoi.parse(Zoi.object(fields, unrecognized_keys: :preserve), input)

{:error, [%{code: :unrecognized_key, message: "unrecognized key: source"}]} =
  Zoi.parse(Zoi.object(fields, unrecognized_keys: :error), input)
```

Agent state rejects undeclared fields at every level. See [Agent State and Schemas](../agents/agent-state-and-schemas.md).

## Define a struct from a schema

Keep one schema as the source of the struct definition. `Zoi.Struct.enforce_keys/1` returns the required fields, and `Zoi.Struct.struct_fields/1` returns the fields with their defaults.

```elixir
defmodule SchemaGuide.Invoice do
  @schema Zoi.struct(__MODULE__, %{
            number: Zoi.string(),
            memo: Zoi.string() |> Zoi.nullable() |> Zoi.optional(),
            status: Zoi.enum([:open, :paid]) |> Zoi.default(:open)
          }, unrecognized_keys: :error)

  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  def schema, do: @schema
end
```

A struct schema accepts a struct, not a plain map, unless you set `coerce: true`. An optional field needs `Zoi.nullable/1` too, because an unset struct field holds `nil`.

```elixir
:ok = Jido.Schema.validate(SchemaGuide.Invoice.schema(), %SchemaGuide.Invoice{number: "INV-7"})

{:error, [%{code: :invalid_type}]} = Zoi.parse(SchemaGuide.Invoice.schema(), %{number: "INV-7"})
```

To turn JSON into a struct, use a [codec](versioned-documents.md).

## Read validation errors

Each failure is a list of error values. Read them with the helper functions, and match on the code and path. Keep messages for people.

```elixir
lines = Zoi.list(Zoi.object(%{sku: Zoi.string()}, unrecognized_keys: :preserve))

{:error, [error]} = Zoi.parse(lines, [%{sku: "A-1"}, %{sku: 7}])

:invalid_type = Jido.Schema.error_code(error)
[1, :sku] = Jido.Schema.error_path(error)
"invalid type: expected string" = Jido.Schema.error_message(error)
"invalid type: expected string, at [1].sku" = Zoi.prettify_errors([error])
```

`Zoi.parse!/3` raises `Zoi.ParseError` instead of returning an error tuple. Action validation wraps these errors in the shared taxonomy described in [Jido Error Contracts](error-contracts.md).

## Check authoring data

`Jido.Schema.validate_static/1` checks that a term holds no anonymous functions, PIDs, ports, references, lazy schemas, or improper lists. Jido uses it for data that compile-time definitions embed and that Catalog entries hold. The error names the first bad path.

```elixir
:ok = Jido.Schema.validate_static(%{steps: [:load, :charge], limit: 10})

{:error, "runtime process values are not supported at [:steps, 1]"} =
  Jido.Schema.validate_static(%{steps: [:load, self()]})
```

## Project a schema to JSON Schema

`Zoi.to_json_schema/1` returns a map with atom keys. An open schema reports `additionalProperties: true`. Jido's tool and codec exports adjust the `required` list to allow the caller to omit defaulted inputs.

```elixir
%{
  type: :object,
  additionalProperties: true,
  required: [:invoice_number],
  properties: %{invoice_number: %{type: :string}}
} = Zoi.to_json_schema(Zoi.object(%{invoice_number: Zoi.string()}, unrecognized_keys: :preserve))
```

## Related

- [Schemas and Validation](../actions/schemas-validation.md) applies these schemas to Action input and output.
- [Signal Data Schemas](../signals/signal-data-schemas.md) applies them to Signal data.
- [Jido.Codec Documents](versioned-documents.md) maps a schema to JSON.
