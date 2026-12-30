defmodule Jido.Examples.ReleaseGate do
  @moduledoc "Use Membership to collect build and test reports. The host records each release decision."

  alias Jido.{Agent, Joi}
  alias Jido.Plugin.Membership

  use Jido.Agent,
    name: "release_gate",
    plugins: [{Membership, %{share_type: "examples.11.16.step.open", receipt_type: "examples.11.16.step.done"}}]

  state do
    schema Joi.object(%{checks: Joi.map(Joi.string(), Joi.enum([:passed, :failed])) |> Joi.default(%{})})
  end

  routes do
    signal_source "/examples/11/16"

    route "examples.11.16.step.open", as: :open do
      action %{}, schema: Joi.object(%{swarm_id: Joi.string(), round: Joi.integer() |> Joi.min(1)}), context: ctx do
        {:ok, %{ctx.agent_state | checks: %{}}}
      end
    end

    route "examples.11.16.step.done", as: :done do
      action %{from: job, result: result},
        schema:
          Joi.object(%{
            swarm_id: Joi.string(),
            round: Joi.integer() |> Joi.min(1),
            from: Joi.string(),
            result: Joi.enum([:passed, :failed])
          }),
        context: ctx do
        state = ctx.agent_state
        {:ok, %{state | checks: Map.put(state.checks, job, result)}}
      end
    end
  end

  def new!(run_id) do
    membership = %{swarm_id: run_id, expected: MapSet.new(~w(build test))}
    instantiate!(id: run_id, state: %{membership: membership})
  end

  # Membership checks for missing reports. Only the host can check for a missing receipt.
  def open_next(gate, receipts) do
    case release_key(gate) do
      {_, _} = key when not is_map_key(receipts, key) ->
        {:error, :release_not_recorded}

      _ ->
        round = gate.state.membership.sent + 1
        Agent.cmd(gate, open_signal!(%{swarm_id: gate.id, round: round}))
    end
  end

  def release_key(gate) do
    membership = gate.state.membership

    if Membership.complete?(membership, membership.sent) do
      {membership.swarm_id, membership.sent}
    end
  end

  def report(gate, round, job, result) do
    signal = done_signal!(%{swarm_id: gate.id, round: round, from: job, result: result})
    Agent.cmd(gate, signal)
  end

  # The host keeps its own receipts. It can see the same key again after a restart.
  def record(gate, receipts) do
    case release_key(gate) do
      nil ->
        :no_release

      key when is_map_key(receipts, key) ->
        {:already_recorded, key, receipts}

      key ->
        decision = if gate.state.checks == %{"build" => :passed, "test" => :passed}, do: :publish, else: :hold
        {:recorded, key, Map.put(receipts, key, decision)}
    end
  end
end
