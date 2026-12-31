defmodule Jido.Plugin.Bus.ReceiptClient do
  @moduledoc """
  A durable `Jido.Plugin.Bus.Client` that commits the last delivery with
  the Agent state. Use this Plugin instead of Client for one named Bus.

      plugins: [
        {Jido.Plugin.Bus.ReceiptClient,
         %{bus: :orders, path: "order.new", durable: "inbox"}}
      ]

  The Plugin owns `:bus_receipt`. Actions must preserve Plugin fields.
  A matching record on reattachment is acknowledged without a new Turn.
  A new publication of the same Signal is a different record. Direct
  commands and failed Turns cannot advance the receipt.

  Use a trusted local Bus and one consumer. The host must protect the
  Agent checkpoint, which contains the full Signal. The default memory
  Bus loses its records on restart. A receipt proves a Turn commit only.
  Effects can still be lost after commit. This is for immediate Turns.
  A suspended Turn needs the same live delivery to revalidate admission.
  """

  use Jido.Plugin,
    option_keys: [agent_server: [:bus, :durable, :jido, :path, :retry_delay_ms, :start_from, :timeout]]

  alias Jido.Joi
  alias Jido.Plugin.Bus.Client

  @impl true
  def validate_options(opts) do
    cond do
      not is_binary(opts[:durable]) or opts[:durable] == "" -> {:error, :durable_subscription_required}
      is_pid(opts[:bus]) or is_nil(opts[:bus]) -> {:error, :named_bus_required}
      true -> :ok
    end
  end

  @impl true
  def state_spec(_opts), do: {:bus_receipt, Joi.map() |> Joi.nullable() |> Joi.default(nil)}

  @impl true
  defdelegate child_spec(init), to: Client.Server

  @impl true
  defdelegate await_ready(runtime, opts), to: Client.Server

  @impl true
  def admit(runtime, %{caller_context: %{bus_attempt: attempt}, signal: signal}, opts) do
    GenServer.call(runtime, {:delivery, attempt, signal}, Keyword.get(opts, :timeout, 5_000))
  end

  def admit(_, _, _), do: {:ok, nil}

  @impl true
  def reduce(%{admission_token: nil, plugin_state: last}, _opts), do: {:ok, last}
  def reduce(%{admission_token: key, signal: signal}, _opts), do: {:ok, Map.put(key, :signal, signal)}
end
