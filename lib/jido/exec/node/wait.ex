defmodule Jido.Exec.Node.Wait do
  @moduledoc false
  alias Jido.Exec.ValueResolver
  alias Jido.Exec.Wait, as: WaitValue
  alias Runic.Workflow.{Fact, Runnable}
  alias Runic.Workflow.Events.{ActivationConsumed, FactProduced}

  @enforce_keys [:id, :name, :hash, :options, :node_path]
  defstruct [:id, :name, :hash, :options, :node_path, :location]
  @type t :: %__MODULE__{}

  @doc false
  @spec new(keyword()) :: t()
  def new(opts) do
    id = Keyword.fetch!(opts, :id)

    struct!(
      __MODULE__,
      Keyword.put(
        opts,
        :hash,
        Runic.Identity.digest(:component_definition, %{
          kind: :jido_wait,
          version: 1,
          id: inspect(id)
        })
      )
    )
  end

  @doc false
  @spec open(t(), Runnable.t()) :: Runnable.t()
  def open(node, runnable) do
    runtime = runnable.context.run_context

    case Map.get(runtime, :__jido_wait_host__) do
      %{execution_id: execution_id, clock: clock} ->
        bindings = Jido.Exec.Fact.value(runnable.input_fact)

        with {:ok, now} <- read_clock(clock),
             {:ok, id} <- wait_id(execution_id, runnable.activation_id),
             {:ok, options} <-
               resolve_options(node.options, ValueResolver.resolver_state(bindings, runtime), now),
             {:ok, request} <-
               WaitValue.record(%{
                 id: id,
                 execution_id: execution_id,
                 node_hash: node.hash,
                 input_id: runnable.input_fact.hash,
                 path: node.node_path,
                 options: options,
                 opened_at: now
               }) do
          fact =
            Fact.new(
              value: request,
              meta: %{jido_wait_record: true},
              ancestry: {node.hash, runnable.input_fact.hash}
            )

          # Opening a wait consumes this activation without producing output.
          # A skip would suppress downstream work, including earlier join inputs.
          Runnable.complete(runnable, :waiting, [
            FactProduced.new(fact,
              producer_label: :state_produced,
              weight: runnable.context.ancestry_depth + 1
            ),
            %ActivationConsumed{
              fact_hash: runnable.input_fact.hash,
              node_hash: node.hash,
              from_label: :runnable
            }
          ])
        else
          {:error, [error | _]} -> Runnable.fail(runnable, error)
          {:error, error} -> Runnable.fail(runnable, error)
        end

      _ ->
        Runnable.fail(runnable, unsupported())
    end
  end

  defp resolve_options(options, state, now) do
    Jido.Flow.Component.sequence(options, fn option ->
      with {:ok, match} <- ValueResolver.resolve(option.match, state),
           :ok <- validate_match(match) do
        {:ok,
         %{
           name: option.name,
           event: option.event,
           match: match,
           deadline: if(is_integer(option.after_ms), do: now + option.after_ms)
         }}
      end
    end)
  end

  defp validate_match(match) when is_map(match) and not is_struct(match) do
    case Jido.Codec.Term.validate(match, :match) do
      :ok ->
        :ok

      {:error, path} ->
        {:error,
         Jido.Error.validation_error("wait match must be a portable term", %{
           path: path,
           reason: :non_portable_wait_match
         })}
    end
  end

  defp validate_match(_match),
    do: {:error, Jido.Error.validation_error("wait match must resolve to a map")}

  defp wait_id(execution_id, activation_id) do
    if Jido.Codec.Term.valid?(execution_id) do
      {:ok, to_string(Runic.Identity.derive(:activation, [execution_id, activation_id]))}
    else
      {:error, Jido.Error.config_error("wait operation rejected", %{reason: :invalid_wait})}
    end
  rescue
    Runic.Identity.CanonicalError ->
      {:error, Jido.Error.config_error("wait operation rejected", %{reason: :invalid_wait})}
  end

  defp read_clock(clock) when is_function(clock, 0), do: read_clock(clock.())
  defp read_clock(now) when is_integer(now) and now >= 0, do: {:ok, now}

  defp read_clock(_),
    do: {:error, Jido.Error.config_error("invalid wait clock", %{reason: :invalid_clock})}

  @doc false
  @spec validate_host(Runic.Workflow.t(), map()) :: :ok | {:error, Exception.t()}
  def validate_host(workflow, runtime \\ %{}) do
    if not Map.has_key?(runtime, :__jido_wait_host__) and
         Enum.any?(Multigraph.vertices(workflow.graph), &is_struct(&1, __MODULE__)),
       do: {:error, unsupported()},
       else: :ok
  end

  defp unsupported,
    do:
      Jido.Error.config_error("execution host does not support waits", %{
        reason: :unsupported_host,
        capability: :waits
      })
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Node.Wait do
  def identity_document(node), do: %{kind: :jido_wait, version: 1, id: inspect(node.id)}
end

defimpl Runic.Workflow.Invokable, for: Jido.Exec.Node.Wait do
  def match_or_execute(_node), do: :execute
  defdelegate prepare(node, workflow, fact), to: Runic.Workflow.SingleOutput
  defdelegate execute(node, runnable), to: Jido.Exec.Node.Wait, as: :open

  def invoke(node, workflow, fact) do
    {:ok, runnable} = prepare(node, workflow, fact)
    Runic.Workflow.apply_runnable(workflow, execute(node, runnable))
  end
end

defimpl Runic.Component, for: Jido.Exec.Node.Wait do
  alias Jido.Exec.Node.Lifecycle

  def connectable?(_node, _other), do: true

  def connect(node, parent, workflow), do: Lifecycle.connect(node, parent, workflow, :wait)

  def source(node) do
    opts = node |> Map.from_struct() |> Map.delete(:hash) |> Map.to_list()
    quote do: Jido.Exec.Node.Wait.new(unquote(Macro.escape(opts)))
  end

  def hash(node), do: node.hash
  def inputs(_node), do: [bindings: [type: :any]]

  def outputs(_node) do
    [value: [type: :any], effects: [type: :any], control: [type: :any]]
  end
end
