defmodule Jido.Examples.BidRound do
  @moduledoc "Collect one price per worker before choosing who gets a job."

  alias Jido.{Agent, Joi}
  alias Jido.Plugin.Membership

  use Jido.Agent,
    name: "worker_bids",
    plugins: [{Membership, %{share_type: "examples.11.15.job.open", receipt_type: "examples.11.15.worker.bid"}}]

  state do
    schema Joi.object(%{bids: Joi.map(Joi.string(), Joi.integer() |> Joi.min(0)) |> Joi.default(%{})})
  end

  routes do
    signal_source "/examples/11/15"

    route "examples.11.15.job.open", as: :open do
      action %{}, schema: Joi.object(%{swarm_id: Joi.string(), round: Joi.literal(1)}), context: ctx do
        {:ok, ctx.agent_state}
      end
    end

    route "examples.11.15.worker.bid", as: :bid do
      action %{from: worker, cost: cost},
        schema: Joi.object(%{swarm_id: Joi.string(), round: Joi.literal(1), from: Joi.string(), cost: Joi.integer()}),
        context: ctx do
        # A failed Action leaves the worker free to submit a corrected bid.
        if cost < 0 do
          {:error, :negative_cost}
        else
          state = ctx.agent_state
          {:ok, %{state | bids: Map.put(state.bids, worker, cost)}}
        end
      end
    end
  end

  def open(job_id) do
    membership = %{swarm_id: job_id, expected: MapSet.new(~w(ash birch cedar))}
    job = instantiate!(id: job_id, state: %{membership: membership})
    Agent.cmd(job, open_signal!(%{swarm_id: job_id, round: 1}))
  end

  def bid(job, worker, cost) do
    signal = bid_signal!(%{swarm_id: job.id, round: 1, from: worker, cost: cost})
    Agent.cmd(job, signal)
  end

  def result(job) do
    %{membership: round, bids: bids} = job.state

    if Membership.complete?(round, 1) do
      {worker, cost} = Enum.min_by(bids, fn {id, price} -> {price, id} end)
      {:winner, worker, cost}
    else
      missing = MapSet.difference(round.expected, round.received_from)
      {:waiting, Enum.sort(missing)}
    end
  end
end
