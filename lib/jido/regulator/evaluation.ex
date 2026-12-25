defmodule Jido.Regulator.Evaluation do
  @moduledoc false
  alias Jido.Agent.Schema
  alias Jido.{Exec, Joi}

  @attempt_limit 3
  @window_ms :timer.minutes(1)
  @deadline_ms 1_500

  @reading Joi.object(
             %{
               compliant: Joi.boolean(),
               evidence: Joi.map() |> Joi.refine({__MODULE__, :validate_evidence, []}) |> Joi.optional(),
               guidance: Joi.string() |> Joi.optional()
             },
             unrecognized_keys: :error
           )

  @type state() :: %{
          last: map() | nil,
          last_attempt: atom() | nil,
          attempts: non_neg_integer(),
          repairs: non_neg_integer(),
          paused: boolean(),
          recent: [integer()]
        }

  @spec check_schema() :: Joi.schema()
  def check_schema, do: @reading

  @spec validate_options([map()], keyword()) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def validate_options(controls, opts) do
    allow = Keyword.get(opts, :allow, [])
    context = Keyword.get(opts, :context, %{})

    if Keyword.keyword?(allow) and Enum.uniq(Keyword.keys(allow)) == Keyword.keys(allow) and
         Enum.all?(allow, fn {name, fix} ->
           not is_nil(fix) and Enum.any?(controls, &(&1.name == name and &1.fix == fix))
         end) and is_map(context) and not is_struct(context) do
      :ok
    else
      Schema.authoring_error("Expected a host context map and named, declared fix targets")
    end
  end

  @spec initial() :: state()
  def initial, do: %{last: nil, last_attempt: nil, attempts: 0, repairs: 0, paused: false, recent: []}

  @spec run(map(), %{optional(atom()) => state()}, keyword()) :: %{optional(atom()) => state()}
  def run(config, previous, opts), do: run(config, previous, opts, nil)

  @spec run(map(), %{optional(atom()) => state()}, keyword(), integer() | nil) :: %{optional(atom()) => state()}
  def run(config, previous, opts, deadline) do
    context = Keyword.get(opts, :context, %{})
    allow = Keyword.get(opts, :allow, [])

    Map.new(config.controls, fn item ->
      state = Map.get(previous, item.name, initial())
      authorized = config.mode == :enforce and item.fix != nil and allow[item.name] == item.fix
      {item.name, evaluate(item, state, context, authorized, deadline)}
    end)
  end

  defp evaluate(item, state, context, authorized, deadline) do
    reading = read(item, context, deadline)
    minute = System.system_time(:millisecond) - @window_ms
    recent = Enum.filter(state.recent, &(&1 > minute))
    state = %{state | last: reading, recent: recent}

    cond do
      reading.status == :met and is_map_key(reading, :evidence) -> %{state | paused: false}
      reading.status != :drift or not authorized or state.paused -> state
      not Map.has_key?(reading, :evidence) -> state
      repair_limited?(recent, deadline) -> %{state | last: Map.put(reading, :limited, true)}
      true -> repair(item, state, context, deadline)
    end
  end

  defp repair_limited?(recent, deadline) do
    length(recent) >= @attempt_limit or remaining(deadline) < 2 * @deadline_ms
  end

  defp read(item, context, deadline) do
    with {:ok, %{compliant: verdict} = result} when is_boolean(verdict) <-
           execute(item.check, item.params, context, deadline),
         :ok <- Joi.validate(@reading, result) do
      Map.put(result, :status, if(verdict, do: :met, else: :drift))
    else
      _invalid -> %{status: :unknown}
    end
  end

  @spec validate_evidence(term(), term()) :: :ok | {:error, String.t()}
  def validate_evidence(evidence, _opts) do
    if is_map(evidence) and map_size(evidence) > 0 and Jido.Codec.Term.valid?(evidence) and known?(evidence) do
      :ok
    else
      {:error, "Expected a nonempty map of known, portable observations"}
    end
  end

  defp known?(value) when is_struct(value), do: false
  defp known?(value) when is_map(value), do: Enum.all?(value, fn {key, item} -> known?(key) and known?(item) end)
  defp known?(value) when is_list(value), do: Enum.all?(value, &known?/1)
  defp known?(value) when is_tuple(value), do: known?(Tuple.to_list(value))
  defp known?(value), do: value not in [nil, :unknown]

  defp repair(item, state, context, deadline) do
    observation = Map.delete(state.last, :status)
    now = System.system_time(:millisecond)
    response = execute(item.fix, item.params, Map.put(context, :regulator, observation), deadline)

    verification =
      case read(item, context, deadline) do
        %{evidence: _} = verified -> verified
        _ -> %{status: :unknown}
      end

    status = outcome(response, verification.status)

    %{
      state
      | last: %{status: status, observation: observation, verification: verification},
        last_attempt: status,
        attempts: state.attempts + 1,
        repairs: state.repairs + if(status == :repaired, do: 1, else: 0),
        paused: verification.status != :met,
        recent: [now | state.recent]
    }
  end

  defp outcome(_response, :unknown), do: :unverified
  defp outcome({:error, %{details: %{reason: :conflict}}}, _), do: :conflict
  defp outcome({:ok, _}, :met), do: :repaired
  defp outcome(_response, _status), do: :failed

  # Reserve time to publish the completed observations before the server ends dispatch.
  defp remaining(nil), do: :infinity
  defp remaining(deadline), do: deadline - System.monotonic_time(:millisecond) - 100

  defp execute(target, params, context, deadline) do
    case min(@deadline_ms, remaining(deadline)) do
      ms when ms > 0 -> Exec.run(target, params, context, deadline_ms: ms)
      _ -> {:error, :batch_deadline}
    end
  end
end
