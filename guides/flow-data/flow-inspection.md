# Inspect Flows

Read the dependency graph, canonical order, and metadata of a `Jido.Flow` value without running it.
Use these functions in tests, admin tools, and debugging. None of them runs an Action.

This guide uses one Flow:

```elixir
defmodule ShippingInspection.Work do
  use Jido.Action, name: "shipping_work"

  @impl true
  def run(params, _context), do: {:ok, params}
end

defmodule ShippingInspection.Definition do
  alias Jido.Flow.Ref

  def flow, do: Jido.Flow.new!(attrs())

  def attrs do
    %{
      name: "ship_order",
      description: "Reserve stock, buy a label, and notify the customer",
      components: [
        %{
          kind: :step,
          name: "notify",
          action: ShippingInspection.Work,
          params: %{tracking: Ref.result("label", :tracking)},
          needs: ["audit"],
          meta: %{team: "fulfillment"}
        },
        %{
          kind: :step,
          name: "label",
          action: ShippingInspection.Work,
          params: %{sku: Ref.result("reserve", :sku)}
        },
        %{
          kind: :step,
          name: "audit",
          action: ShippingInspection.Work,
          params: %{order_id: Ref.input(:order_id)}
        },
        %{
          kind: :step,
          name: "reserve",
          action: ShippingInspection.Work,
          params: %{sku: Ref.input(:sku)}
        }
      ],
      output: Ref.result("notify")
    }
  end
end
```

## Read dependencies

`Jido.Flow.dependencies/1` returns three lists for each component:

- `needs` holds explicit control order.
- `references` holds the components named by result references.
- `effective` holds both, sorted and without duplicates. This set orders the component.

```elixir
flow = ShippingInspection.Definition.flow()

{:ok, dependencies} = Jido.Flow.dependencies(flow)

%{needs: ["audit"], references: ["label"], effective: ["audit", "label"]} =
  dependencies["notify"]

%{needs: [], references: [], effective: []} = dependencies["audit"]
```

You can turn this map into a diagram. This code prints Mermaid edges:

```elixir
{:ok, dependencies} = Jido.Flow.dependencies(ShippingInspection.Definition.flow())

edges =
  for {name, %{effective: effective}} <- Enum.sort(dependencies), source <- effective do
    "#{source} --> #{name}"
  end

["reserve --> label", "audit --> notify", "label --> notify"] = edges
```

See [Flow Dependencies](../flows/flow-dependencies.livemd) for how dependencies affect execution.

## Locate each use of a result

Use `Jido.Flow.references/1` to connect a producer field to a specific consumer
field. A component can read the same result in several places. Each read has
its own entry, including reads in Choice conditions and in the Flow output.

```elixir
{:ok, sites} = Jido.Flow.references(ShippingInspection.Definition.flow())

[
  %{producer: "reserve", result_path: [:sku], consumer: "label", field_path: [:call, :params, :sku]},
  %{producer: "label", result_path: [:tracking], consumer: "notify", field_path: [:call, :params, :tracking]},
  %{producer: "notify", result_path: [], consumer: :output, field_path: []}
] = sites
```

The producer path starts at the result. The consumer path starts at the
canonical component, or at the output expression for `:output`. An empty path
selects the entire value. List and expression operand indexes start at zero.
For example, `[:options, 1, :condition, :operands, 0]` selects the first
operand of the second Choice condition.

The `audit` dependency appears only in `needs` because `notify` does not read
its result. Read `dependencies/1` for control order. Inspect each nested Flow
separately to keep its component names local to that graph.

## Read the canonical form

`Jido.Flow.to_map/1` returns canonical inspection data. It orders components by dependency level, then by name. An authored `:step` becomes a `:call` with a nested Action target and parameters. Timer, Await, and Selection all become `:wait`.

```elixir
map = Jido.Flow.to_map(ShippingInspection.Definition.flow())

["audit", "reserve", "label", "notify"] = Enum.map(map.components, & &1.name)
%{kind: :call, needs: ["audit"], meta: %{team: "fulfillment"}} = List.last(map.components)
```

References stay `Jido.Flow.Ref` structs and schemas stay Joi values. For database storage, use the versioned JSON document. [Store Flows as JSON](flow-storage.md)

## Edit an authoring map

Keep the authoring map as the source for `Jido.Flow.new/1`. Update one Step, rebuild the Flow, and check its new dependencies.

```elixir
attrs = ShippingInspection.Definition.attrs()

edited =
  update_in(attrs.components, fn components ->
    Enum.map(components, fn
      %{name: "notify"} = step -> %{step | needs: ["reserve"]}
      step -> step
    end)
  end)

{:ok, revised} = Jido.Flow.new(edited)
{:ok, %{dependencies: dependencies}} = Jido.Flow.explain(revised)
%{needs: ["reserve"], references: ["label"]} = dependencies["notify"]
```

A reverse projection would need an editor use case with a defined source format. For example, an editor that must retain a single-option Selection needs its original declaration because a lowered Wait does not record which syntax produced it.

## Get everything at once

`Jido.Flow.explain/1` combines the canonical form with dependencies and identity. It validates the Flow first, and it returns `{:error, exception}` for an invalid value.

```elixir
{:ok, explanation} = Jido.Flow.explain(ShippingInspection.Definition.flow())

%{
  version: 1,
  kind: :flow,
  name: "ship_order",
  description: "Reserve stock, buy a label, and notify the customer",
  components: [%{name: "audit"} | _],
  dependencies: %{"notify" => %{effective: ["audit", "label"]}},
  requirements: [],
  advisories: [],
  output: %Jido.Flow.Ref{source: :result, component: "notify"},
  identity: %{algorithm: :sha256}
} = explanation
```

The `version` key is the version of this inspection format. The `identity` value equals the result of `Jido.Flow.semantic_identity/1`. See [Flow Identity](flow-identity-and-versioning.md).

## Check a value

`Jido.Flow.validate/1` checks the exact canonical structure, including schemas, expressions, references, and cycles. It catches a struct that was edited by hand.

```elixir
flow = ShippingInspection.Definition.flow()
{:ok, ^flow} = Jido.Flow.validate(flow)

edited = put_in(flow.components["audit"].needs, ["notify"])

{:error, error} = Jido.Flow.validate(edited)
"flow dependency graph contains a cycle" = Exception.message(error)
%{components: ["audit", "notify"]} = error.details
```

`Jido.Flow.dependencies/1`, `Jido.Flow.explain/1`, and `Jido.Flow.semantic_identity/1` run the same check.

These checks are inert, so they do not load a target. `Jido.Exec.compile/2` checks that each target is a usable Action or Flow and returns a Runic workflow. It also runs no Action.

- Structural validation checks graph shape and references. Inspection reports `:waits` for authored Wait components. It can warn about a result field excluded by a loaded Action's closed output schema.
- Preparation checks target callbacks, statically invalid outputs, and nested Wait restrictions. It leaves dynamic output expressions for execution.
- The execution host checks support for suspension. Invoke can select a target at runtime, so inspect the selected target and use a host that supports its requirements. Runtime validation checks resolved result paths.

```elixir
{:ok, %Runic.Workflow{}} = Jido.Exec.compile(ShippingInspection.Definition.flow(), [])
```

## Inspect a Flow module

A module that uses `Jido.Flow` exposes its definition and metadata. `flow/0` returns the same kind of value as `Jido.Flow.new/1`, so every function above works on it.

```elixir
defmodule ShippingInspection.Label do
  use Jido.Flow,
    id: "shipping/label",
    vsn: 2,
    name: "buy_label",
    description: "Buy a shipping label",
    schema: Jido.Joi.object(%{sku: Jido.Joi.string()})

  flow do
    step "buy", action: ShippingInspection.Work, params: %{sku: input(:sku)}
    output result("buy")
  end
end

"buy_label" = ShippingInspection.Label.name()
{:ok, %{"buy" => %{effective: []}}} = Jido.Flow.dependencies(ShippingInspection.Label.flow())

%{"id" => "shipping/label", "vsn" => 2, "kind" => "flow", "input_schema" => %{}} =
  ShippingInspection.Label.authoring_contract()

{:ok, %{sku: "sku_77"}} = ShippingInspection.Label.validate_params(%{sku: "sku_77"})
{:error, _invalid} = ShippingInspection.Label.validate_params(%{})
```

| Function | Returns |
| --- | --- |
| `flow/0` | The canonical `Jido.Flow` value. |
| `name/0`, `description/0` | The module's metadata. |
| `schema/0`, `output_schema/0` | The input and output Joi schemas. |
| `authoring_contract/0` | A JSON-safe map with `id`, `vsn`, `kind`, `name`, `description`, `input_schema`, and `output_schema`. |
| `validate_params/1`, `validate_output/1` | The validated data or an error, without running Flow work. |
| `step_action/1` | The Action target of one named Step. |

## Related

- [Debug Flows](../flow-runtime/debugging-flows.md) covers what happens during a run.
- [Test Flows](../flow-runtime/testing-flows.livemd) uses these functions in tests.
