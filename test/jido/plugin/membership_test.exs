defmodule Jido.Plugin.MembershipTest do
  use Covenant.Case, component: "jido.plugin.membership", async: true

  alias Jido.{Agent, AgentServer, Persistence, Signal}
  alias Jido.Plugin.Membership
  alias Jido.Test.AgentServer.Registry

  defmodule Job do
    alias Jido.Joi

    use Jido.Agent,
      name: "membership_job",
      plugins: [{Jido.Plugin.Membership, %{share_type: "job.open", receipt_type: "worker.reply"}}]

    state do
      schema Joi.object(%{total: Joi.integer() |> Joi.default(0)})
    end

    routes do
      signal_source "/jobs"

      route "job.open", as: :open do
        action %{}, schema: Joi.map(), context: context do
          {:ok, context.agent_state}
        end
      end

      route "worker.reply", as: :reply do
        action %{cost: cost}, schema: Joi.map(), context: context do
          if cost < 0 do
            {:error, :negative_cost}
          else
            {:ok, Map.update!(context.agent_state, :total, &(&1 + cost))}
          end
        end
      end

      route "job.inspect", as: :inspect_job do
        action %{}, schema: Joi.map(), context: context do
          {:ok, context.agent_state}
        end
      end
    end
  end

  defp job(assignment) do
    Job.instantiate!(
      id: "job-#{System.unique_integer([:positive])}",
      state: %{membership: Map.put(assignment, :swarm_id, "build")}
    )
  end

  defp share(agent, round), do: Agent.cmd(agent, Job.open_signal!(%{swarm_id: "build", round: round}))

  defp reply(agent, round, from, cost \\ 1) do
    Agent.cmd(agent, Job.reply_signal!(%{swarm_id: "build", round: round, from: from, cost: cost}))
  end

  @tag obligation: "jido.plugin.membership.I1"
  test "requires distinct Signal types, an assignment and nonblank IDs" do
    assert Membership.id() == "jido.membership"
    assert Membership.vsn() == 1

    for opts <- [
          [],
          [share_type: "open"],
          [share_type: "open", receipt_type: "open"],
          [share_type: " ", receipt_type: "reply"]
        ] do
      assert {:error, _} = Membership.state_spec(opts)
    end

    for membership <- [
          %{swarm_id: "build"},
          %{swarm_id: " ", expected: MapSet.new()},
          %{swarm_id: "build", schedule: [MapSet.new([" "])]}
        ] do
      assert {:error, _} = Job.instantiate(id: "invalid", state: %{membership: membership})
    end
  end

  @tag obligation: "jido.plugin.membership.I1"
  test "rejects state that cannot describe a valid round" do
    senders = MapSet.new(["a"])
    initial = %{swarm_id: "build", expected: senders}

    for invalid <- [
          %{received_from: senders, received: 1},
          %{sent: 1, received_from: MapSet.new(["other"]), received: 1},
          %{sent: 1, schedule: [MapSet.new()]},
          %{sent: 2, schedule: [senders]},
          %{sent: 2, received: 0},
          %{sent: 2, schedule: [MapSet.new(), senders], received: 1}
        ] do
      state = %{membership: Map.merge(initial, invalid)}
      assert {:error, _} = Job.instantiate(id: "inconsistent", state: state)
    end
  end

  @tag obligation: "jido.plugin.membership.I1"
  test "the Agent definition preserves the configured Signal types in JSON" do
    definition = Job.definition()
    catalog = Registry.for(definition)
    assert {:ok, json} = Registry.encode_json(definition, catalog)
    assert {:ok, ^definition} = Registry.decode_json(json, catalog)
  end

  @tag obligation: "jido.plugin.membership.I2"
  test "counts each sender once, rejects early advances and keeps totals across rounds" do
    agent = job(%{expected: MapSet.new(["a", "b"])})
    refute Membership.complete?(agent.state.membership, 0)
    assert {:error, :share_required} = reply(agent, 1, "a")
    assert {:error, :skipped_round} = share(agent, 2)
    assert {:ok, open, []} = share(agent, 1)
    assert {:error, :duplicate_round} = share(open, 1)
    assert {:error, :unexpected_sender} = reply(open, 1, "c")
    assert {:ok, partial, []} = reply(open, 1, "b", 3)
    assert {:error, :duplicate_sender} = reply(partial, 1, "b")
    assert {:error, :awaiting_receipts} = share(partial, 2)
    assert {:error, :share_required} = reply(partial, 2, "a")
    assert {:ok, done, []} = reply(partial, 1, "a", 4)
    assert done.state.total == 7
    assert Membership.complete?(done.state.membership, 1)
    assert {:error, :duplicate_sender} = reply(done, 1, "a")
    assert {:ok, next, []} = share(done, 2)
    assert {:error, :stale_round} = reply(next, 1, "b")
    assert {:error, :stale_round} = share(next, 1)
    assert %{sent: 2, received: 2, received_from: seen} = next.state.membership
    assert MapSet.size(seen) == 0
    refute Membership.complete?(next.state.membership, 1)
    refute Membership.complete?(next.state.membership, 2)
  end

  @tag obligation: "jido.plugin.membership.I2"
  test "rejects malformed and foreign Signals and ignores unrelated routes" do
    agent = job(%{expected: MapSet.new()})
    assert {:ok, ^agent, []} = Agent.cmd(agent, Job.inspect_job_signal!(%{}))

    for {data, reason} <- [
          {%{}, :invalid_swarm_id},
          {%{swarm_id: " ", round: 1}, :invalid_swarm_id},
          {%{swarm_id: "other", round: 1}, :wrong_swarm},
          {%{swarm_id: "build"}, :invalid_round},
          {%{swarm_id: "build", round: 0}, :invalid_round},
          {%{swarm_id: "build", round: 1.0}, :invalid_round}
        ],
        type <- ["job.open", "worker.reply"] do
      assert {:error, ^reason} = Agent.cmd(agent, Signal.new!(type, data, source: "/jobs"))
    end
  end

  @tag obligation: "jido.plugin.membership.I2"
  test "changes the sender set on share and stops at the end of the schedule" do
    agent = job(%{schedule: [MapSet.new(["a"]), MapSet.new(), MapSet.new(["b"])]})
    assert {:ok, first, []} = share(agent, 1)
    assert {:ok, done, []} = reply(first, 1, "a")
    assert {:ok, empty, []} = share(done, 2)
    assert Membership.complete?(empty.state.membership, 2)
    assert {:error, :unexpected_sender} = reply(empty, 2, "a")
    assert {:ok, third, []} = share(empty, 3)
    assert {:error, :unexpected_sender} = reply(third, 3, "a")
    assert {:ok, final, []} = reply(third, 3, "b")
    assert {:error, :schedule_complete} = share(final, 4)
    assert %{sent: 3, received: 2} = final.state.membership
  end

  @tag obligation: "jido.plugin.membership.I3"
  test "a failed Action on a live Agent leaves the sender available for a retry" do
    agent = job(%{expected: MapSet.new(["a"])})
    runner = __MODULE__.Runner
    worker = __MODULE__.Worker
    start_supervised!({Runic.Runner, name: runner, store: Jido.Persistence.ContinuationStore})
    start_supervised!({AgentServer, agent: agent, runner: runner, name: worker})
    assert :ok = AgentServer.await_ready(worker)
    data = %{swarm_id: "build", round: 1}
    assert {:ok, %{status: :committed}} = AgentServer.call(worker, Job.open_signal!(data))
    before_failure = AgentServer.snapshot(worker).agent.state
    bad = Job.reply_signal!(Map.merge(data, %{from: "a", cost: -1}))
    assert {:ok, %{status: :failed}} = AgentServer.call(worker, bad)
    assert AgentServer.snapshot(worker).agent.state == before_failure
    good = Job.reply_signal!(Map.merge(data, %{from: "a", cost: 2}))
    assert {:ok, %{status: :committed}} = AgentServer.call(worker, good)
    assert {:ok, %{status: :failed}} = AgentServer.call(worker, good)
    assert %{total: 2, membership: %{received: 1} = membership} = AgentServer.snapshot(worker).agent.state
    assert Membership.complete?(membership, 1)
  end

  @tag obligation: "jido.plugin.membership.I3"
  test "a restored Agent rejects a replay and can finish a partial round" do
    agent = job(%{schedule: [MapSet.new(["a", "b"]), MapSet.new()]})
    assert {:ok, open, []} = share(agent, 1)
    assert {:ok, partial, []} = reply(open, 1, "a")
    source = {Persistence.ETS, [table: __MODULE__]}
    assert :ok = Persistence.create_agent(source, partial, namespace: "jobs")
    assert {:ok, restored, 0} = Persistence.load_agent_with_revision(source, Job, agent.id, namespace: "jobs")
    assert restored.state == partial.state
    assert {:error, :duplicate_sender} = reply(restored, 1, "a")
    assert {:ok, done, []} = reply(restored, 1, "b")
    assert {:ok, empty, []} = share(done, 2)
    assert Membership.complete?(empty.state.membership, 2)
    assert :ok = Persistence.delete_agent(source, Job, agent.id, namespace: "jobs")
  end
end
