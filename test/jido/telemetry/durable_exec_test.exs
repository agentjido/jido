defmodule Jido.Telemetry.DurableExecTest do
  use Covenant.Case, component: "jido.execution", async: false
  @moduletag obligation: "jido.execution.I23"

  import Jido.Test.Case, only: [signal: 2]

  alias Jido.Durable
  alias Jido.Telemetry.Exec

  defmodule Work do
    use Jido.Action, name: "durable_telemetry_work"

    @impl true
    def run(%{retry: true}, _) do
      if Agent.get_and_update(__MODULE__, &{&1, false}),
        do: {:error, Jido.Error.execution_error("retry", %{retry: true})},
        else: {:ok, %{done: true}}
    end

    def run(params, _), do: {:ok, params}
  end

  defmodule Order do
    use Jido.Flow, name: "durable_telemetry_order"

    flow do
      step "load", action: Work, params: %{retry: true}
      await "approval", event: "approved", needs: "load"
      step "save", action: Work, params: %{}, needs: "approval"
      output result("save")
    end
  end

  setup do
    start_supervised!(%{id: Work, start: {Agent, :start_link, [fn -> true end, [name: Work]]}})
    handler = make_ref()
    events = for event <- [:start, :stop, :exception], do: [:jido, :action, event]
    :ok = :telemetry.attach_many(handler, events, &__MODULE__.record/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)
  end

  def record([:jido, :action, kind], _, %{action: Work} = metadata, owner),
    do: send(owner, {kind, metadata})

  def record(_, _, _, _), do: :ok

  test "two durable instances distinguish the same execution ID and preserve Agent correlation" do
    Agent.update(Work, fn _ -> false end)

    for {instance, namespace} <- [{__MODULE__.East, "orders/east"}, {__MODULE__.West, "orders/west"}] do
      store = {Jido.Persistence.ETS, table: instance}
      start_supervised!({Jido, name: instance, namespace: namespace, persistence: store}, id: instance)
      opts = [id: "shared", context: %{agent_id: "caller", turn_id: "turn"}]
      assert {:ok, %{state: :waiting}} = Durable.start(instance, Order, signal("order", %{}), opts)

      expected = %{namespace: namespace, id: "shared"}

      for kind <- [:start, :stop] do
        assert_received {^kind, %{durable_ref: ^expected, agent_id: "caller", turn_id: "turn"}}
      end
    end
  end

  test "durable attempts retain a namespace and ID across retry and signal" do
    instance = Module.concat(__MODULE__, Instance)
    namespace = "telemetry/orders"
    store = {Jido.Persistence.ETS, table: instance}
    start_supervised!({Jido, name: instance, namespace: namespace, persistence: store})
    opts = [id: "order-17", exec_opts: [max_attempts: 2, backoff: :none]]
    assert {:ok, %{ref: ref, waits: [wait]}} = Durable.start(instance, Order, signal("order", %{}), opts)
    assert {:ok, %{state: :completed}} = Durable.signal(instance, ref, wait.id, signal("approved", %{}))

    expected = %{namespace: namespace, id: ref.id}

    attempts =
      for {name, outcome} <- [{"load", :error}, {"load", :ok}, {"save", :ok}] do
        assert_received {:start, %{component: ^name, durable_ref: ^expected, attempt_id: attempt} = start}
        assert_received {:stop, %{component: ^name, durable_ref: ^expected, attempt_id: ^attempt, outcome: ^outcome}}
        refute Map.has_key?(start, :agent_id)
        refute Map.has_key?(start, :context)
        attempt
      end

    assert length(Enum.uniq(attempts)) == 3
  end

  test "ordinary execution cannot supply a durable reference through user context" do
    fake = %{namespace: "unknown", id: "claimed"}

    context = %{
      agent_id: "agent",
      durable_ref: fake,
      __jido_wait_host__: %{execution_id: {:jido_execution, "unknown", :durable, :flow, "claimed"}}
    }

    assert {:ok, %{}} = Jido.Exec.run(Work, %{}, context)

    for kind <- [:start, :stop] do
      assert_received {^kind, %{agent_id: "agent"} = metadata}
      refute Map.has_key?(metadata, :durable_ref)
    end
  end

  test "an escaping exception carries the attempt's durable reference" do
    ref = %{namespace: "a", id: "17"}
    metadata = %{action: Work, durable_ref: ref}

    assert_raise RuntimeError, "escaped", fn ->
      Exec.span(:action, metadata, fn -> raise "escaped" end)
    end

    assert_received {:exception, %{durable_ref: ^ref}}
  end
end
