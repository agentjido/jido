defmodule Jido.AI.Reasoning do
  @moduledoc """
  Small inspection helpers for a graph-first AI Agent.

  AI Agent modules expose these helpers through `reasoning/0`, `explain/0`,
  and `preflight/1`. They inspect and compile the root Flow without running it.
  """

  alias Jido.Joi

  @request_type "jido.ai.request"

  @doc "Returns the root reasoning Flow module."
  @spec root(module()) :: module()
  def root(agent) when is_atom(agent) do
    agent
    |> route!()
    |> Map.fetch!(:handler)
    |> Map.fetch!(:target)
  end

  @doc "Returns the root Flow, schemas, defaults, and Agent-local tools."
  @spec explain(module()) :: map()
  def explain(agent) when is_atom(agent) do
    route = route!(agent)
    reasoning = route.handler.target

    %{
      agent: agent,
      reasoning: reasoning,
      defaults: route.defaults,
      input_schema: reasoning.schema(),
      output_schema: reasoning.output_schema(),
      tools: tools(agent),
      flow: reasoning.flow()
    }
  end

  @doc "Validates one request and compiles its root Flow without execution."
  @spec preflight(module(), map() | keyword()) :: {:ok, map()} | {:error, term()}
  def preflight(agent, input) when is_atom(agent) do
    route = route!(agent)
    reasoning = route.handler.target
    actions = tools(agent)

    with {:ok, input} <- input_map(input),
         {:ok, params} <- Jido.Agent.Route.params(route, input),
         {:ok, params} <- Jido.AI.RequestPolicy.prepare_request(reasoning, params, route.defaults, input),
         {:ok, params} <- reasoning.validate_params(params),
         :ok <- Jido.AI.Toolset.validate(actions),
         {:ok, instruction} <- Jido.Instruction.resolve(reasoning, params, %{}),
         {:ok, workflow} <- Jido.Exec.compile(instruction, []) do
      {:ok,
       %{
         agent: agent,
         reasoning: reasoning,
         params: params,
         tools: actions,
         flow: reasoning.flow(),
         workflow: workflow
       }}
    end
  rescue
    error -> {:error, error}
  end

  @doc false
  @spec prompt_cache_schema() :: Joi.schema()
  def prompt_cache_schema do
    Joi.object(
      %{
        enabled: Joi.boolean() |> Joi.default(false),
        ttl: Joi.union([Joi.string(), Joi.integer(gte: 0)]) |> Joi.optional()
      },
      unrecognized_keys: :error
    )
    |> Joi.default(%{enabled: false})
  end

  @doc false
  @spec context_schema() :: Joi.schema()
  def context_schema do
    Joi.object(
      %{
        max_messages: Joi.integer(gte: 1, lte: 512) |> Joi.default(64),
        max_bytes: Joi.integer(gte: 1_024, lte: 2_000_000) |> Joi.default(200_000)
      },
      unrecognized_keys: :error
    )
    |> Joi.default(%{max_messages: 64, max_bytes: 200_000})
  end

  @doc false
  @spec limits_schema(map(), map()) :: Joi.schema()
  def limits_schema(extra_fields \\ %{}, extra_defaults \\ %{}) do
    fields =
      Map.merge(
        %{
          elapsed_ms: Joi.integer(gte: 1, lte: 3_600_000) |> Joi.default(120_000),
          input_chars: Joi.integer(gte: 1) |> Joi.nullable() |> Joi.default(nil),
          input_bytes: Joi.integer(gte: 1) |> Joi.nullable() |> Joi.default(nil),
          input_tokens: Joi.integer(gte: 1) |> Joi.nullable() |> Joi.default(nil),
          output_tokens: Joi.integer(gte: 1) |> Joi.nullable() |> Joi.default(nil),
          total_tokens: Joi.integer(gte: 1) |> Joi.nullable() |> Joi.default(nil),
          total_cost: Joi.number(gte: 0) |> Joi.nullable() |> Joi.default(nil),
          output_chars: Joi.integer(gte: 1, lte: 1_000_000) |> Joi.default(32_000)
        },
        extra_fields
      )

    defaults =
      Map.merge(
        %{
          elapsed_ms: 120_000,
          input_chars: nil,
          input_bytes: nil,
          input_tokens: nil,
          output_tokens: nil,
          total_tokens: nil,
          total_cost: nil,
          output_chars: 32_000
        },
        extra_defaults
      )

    Joi.object(fields, unrecognized_keys: :error) |> Joi.default(defaults)
  end

  @doc false
  @spec recipe_schema(String.t(), map()) :: Joi.schema()
  def recipe_schema(default_instructions, default_options) do
    Joi.object(
      %{
        input: Joi.union([Joi.string(), Joi.list(Joi.map())]),
        instructions: Joi.string() |> Joi.default(default_instructions),
        model: Joi.string() |> Joi.default("openai:gpt-4o-mini"),
        options: Jido.AI.ModelOptions.schema() |> Joi.default(default_options),
        prompt_cache: prompt_cache_schema(),
        context: context_schema(),
        limits: limits_schema()
      },
      unrecognized_keys: :error
    )
  end

  defp route!(agent) do
    case Enum.find(agent.definition().routes, &(&1.path == @request_type)) do
      %{handler: %{kind: :flow, target: target}} = route when is_atom(target) ->
        route

      _route ->
        raise ArgumentError,
              "#{inspect(agent)} does not define one jido.ai.request reasoning Flow"
    end
  end

  defp tools(agent) do
    agent.definition().plugins
    |> Enum.find_value([], fn
      %{provider: Jido.AI.Agent.Plugin, data: %{tools: actions} = data} ->
        actions ++ Jido.AI.Browser.tools(data[:browser])

      _plugin ->
        nil
    end)
  end

  defp input_map(input) when is_map(input) and not is_struct(input), do: {:ok, input}

  defp input_map(input) when is_list(input) do
    if Keyword.keyword?(input), do: {:ok, Map.new(input)}, else: {:error, :invalid_input}
  end

  defp input_map(_input), do: {:error, :invalid_input}
end
