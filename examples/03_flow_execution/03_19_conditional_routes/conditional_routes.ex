defmodule Jido.Examples.ConditionalRoutes do
  @moduledoc "Explicit provider policy composed with ordered SDK Choice execution."

  use Jido.Agent, name: "workflow_routes_agent"

  state do
    schema Zoi.object(
             %{
               route: Zoi.atom() |> Zoi.default(:none),
               result: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{})
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/workflow"

    route "workflow.routes", Jido.Examples.ConditionalRoutes.Pipeline, as: :fetch
  end
end

defmodule Jido.Examples.ConditionalRoutes.Select do
  @moduledoc false

  use Jido.Action,
    name: "workflow_route_select",
    schema:
      Zoi.object(
        %{
          route: Zoi.enum([:primary, :second, :fallback, :reject]),
          value: Zoi.map(unrecognized_keys: :preserve) |> Zoi.optional()
        },
        unrecognized_keys: :preserve
      )

  @impl true
  def run(input, context) do
    case input.route do
      :reject ->
        {:error, Jido.Error.execution_error("primary rejected", stage: :reject)}

      :fallback ->
        {module, client} = context.service

        case module.call(client, :fallback, %{}) do
          {:ok, value} ->
            {:ok, %{route: :fallback, result: value}}

          {:error, reason} ->
            {:error, Jido.Error.execution_error("fallback failed", reason: reason)}
        end

      route ->
        {:ok, %{route: route, result: input.value}}
    end
  end
end

defmodule Jido.Examples.ConditionalRoutes.Pipeline do
  @moduledoc "The first matching Choice runs; expected failure capture is explicit."

  use Jido.Flow,
    name: "workflow_routes",
    schema: Zoi.object(%{}, unrecognized_keys: :preserve),
    output_schema:
      Zoi.object(%{route: Zoi.atom(), result: Zoi.map(unrecognized_keys: :preserve)}, unrecognized_keys: :preserve)

  flow do
    step "fetch", [params <- input(), ctx <- context()] do
      {module, client} = ctx.service

      case module.call(client, :primary, params) do
        {:ok, value} -> {:ok, %{status: :ok, value: value, reason: nil}}
        {:error, reason} -> {:ok, %{status: :error, value: %{}, reason: reason}}
      end
    end

    choice "route" do
      option "primary",
        condition: result("fetch", :status) == :ok,
        action: Jido.Examples.ConditionalRoutes.Select,
        params: %{route: :primary, value: result("fetch", :value)}

      option "also_matches",
        condition: result("fetch", :status) == :ok,
        action: Jido.Examples.ConditionalRoutes.Select,
        params: %{route: :second, value: result("fetch", :value)}

      option "fallback",
        condition: result("fetch", :reason) == :unavailable,
        action: Jido.Examples.ConditionalRoutes.Select,
        params: %{route: :fallback}

      otherwise action: Jido.Examples.ConditionalRoutes.Select, params: %{route: :reject}
    end

    output result("route")
  end
end
