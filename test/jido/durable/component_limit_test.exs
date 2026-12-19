defmodule Jido.Durable.ComponentLimitTest do
  use Covenant.Case, component: "jido.durable.debugging", async: false
  @moduletag obligation: "jido.durable.debugging.I3"

  alias Jido.Durable
  alias Jido.Persistence.ETS

  defmodule Probe do
    use Jido.Action, name: "durable_component_probe"

    @impl true
    def run(%{step: step} = params, _context) do
      send(Jido.Durable.ComponentLimitTest, {:entered, step})
      if step == :reject, do: :ets.insert(Jido.Durable.ComponentLimitTest, {:reject, true})
      {:ok, params}
    end
  end

  defmodule RejectStore do
    defdelegate validate_options(opts), to: ETS
    defdelegate get(key, opts), to: ETS
    defdelegate delete(key, opts), to: ETS

    def compare_and_swap(key, expected, value, opts) do
      if :ets.member(Jido.Durable.ComponentLimitTest, :reject),
        do: {:error, {:rejected, :test_failure}},
        else: ETS.compare_and_swap(key, expected, value, opts)
    end
  end

  defmodule Chain do
    use Jido.Flow, name: "durable_component_chain"

    flow do
      step "first", action: Probe, params: %{step: input(:first)}
      step "second", action: Probe, params: %{step: 2, prior: result("first")}
      step "third", action: Probe, params: %{step: 3, prior: result("second")}
      output result("third")
    end
  end

  defmodule Decision do
    use Jido.Flow, name: "durable_component_decision"

    flow do
      await "permission", event: "component.approved"
      step "after", action: Probe, params: %{step: 1, approval: result("permission")}
      step "final", action: Probe, params: %{step: 2}, needs: "after"
      output result("final")
    end
  end

  defmodule Branches do
    use Jido.Flow, name: "durable_component_branches"

    flow do
      step "left", action: Probe, params: %{step: :left}
      step "right", action: Probe, params: %{step: :right}

      parallel "both" do
        action "a", Probe, params: %{step: :a, prior: result("left")}
        action "b", Probe, params: %{step: :b, prior: result("right")}
      end

      step "final", action: Probe, params: %{step: :final}, needs: "both"
      output result("final")
    end
  end

  defmodule Timers do
    use Jido.Flow, name: "durable_component_timers"

    flow do
      timer "left", after_ms: 5_000
      timer "right", after_ms: 5_000
      output %{left: result("left"), right: result("right")}
    end
  end

  setup context do
    Process.register(self(), __MODULE__)
    :ets.new(__MODULE__, [:named_table, :public])
    name = __MODULE__.Instance
    store = if context[:reject], do: RejectStore, else: ETS
    child = {Jido, name: name, namespace: "durable/limit", persistence: {store, table: __MODULE__.Store}}
    start_supervised!(child, id: name)
    %{jido: name, child: child}
  end

  test "a fresh budget continues from the confirmed component after restart", c do
    assert {:ok, %{state: :ready, ref: ref}} = Durable.start(c.jido, Chain, input(), max_components: 1)
    assert_received {:entered, 1}
    refute_received {:entered, _}
    assert {:ok, %{confirmed_paths: [["first"]]}} = Durable.inspect_execution(c.jido, ref)

    :ok = stop_supervised(c.jido)
    start_supervised!(c.child, id: c.jido)
    assert {:ok, %{state: :ready}} = Durable.status(c.jido, ref)
    assert {:ok, %{state: :completed}} = Durable.resume(c.jido, ref, max_components: 2)
    assert_received {:entered, 2}
    assert_received {:entered, 3}
    refute_received {:entered, _}
    assert {:ok, %{step: 3, prior: %{step: 2, prior: %{step: 1}}}} = Durable.result(c.jido, ref)
  end

  test "a signal continues past an existing wait with one component of work", c do
    assert {:ok, %{state: :waiting, ref: ref, waits: [wait]}} =
             Durable.start(c.jido, Decision, input(), max_components: 1)

    signal = Jido.Signal.new!("component.approved", %{}, source: "/test")
    assert {:ok, %{state: :ready, waits: []}} = Durable.signal(c.jido, ref, wait.id, signal, max_components: 1)
    assert_received {:entered, 1}
    refute_received {:entered, _}
    assert {:ok, %{state: :completed}} = Durable.signal(c.jido, ref, wait.id, signal, max_components: 1)
    assert_received {:entered, 2}
    refute_received {:entered, _}
    assert {:ok, %{inputs: [_]}} = Durable.inspect_execution(c.jido, ref)
  end

  test "opening each independent timer counts once and resolving due timers is free", c do
    assert {:ok, %{state: :ready, ref: ref, waits: [first], next_wake_at: 5_100}} =
             Durable.start(c.jido, Timers, input(), now: 100, max_components: 1)

    assert {:ok, %{state: :waiting, waits: [_, _] = waits}} =
             Durable.resume(c.jido, ref, now: 100, max_components: 1)

    assert first in waits
    assert {:ok, %{state: :completed, waits: []}} = Durable.resume(c.jido, ref, now: 5_100, max_components: 1)
  end

  test "independent components stop separately and a parallel block counts once", c do
    assert {:ok, %{state: :ready, ref: ref}} = Durable.start(c.jido, Branches, input(), max_components: 1)
    assert_received {:entered, first}
    assert first in [:left, :right]
    refute_received {:entered, _}

    assert {:ok, %{state: :ready}} = Durable.resume(c.jido, ref, max_components: 2)
    assert_received {:entered, second}
    assert Enum.sort([first, second]) == [:left, :right]
    assert_received {:entered, :a}
    assert_received {:entered, :b}
    refute_received {:entered, _}
    assert {:ok, %{state: :completed}} = Durable.resume(c.jido, ref, max_components: :infinity)
    assert_received {:entered, :final}
  end

  @tag :reject
  test "a rejected checkpoint cannot report a successful pause or admit a successor", c do
    signal = input(:reject)
    assert {:error, _} = Durable.start(c.jido, Chain, signal, max_components: 1)
    assert_received {:entered, :reject}
    refute_received {:entered, _}
    assert {:ok, ref} = Durable.ref(c.jido, signal.id)
    assert {:ok, %{confirmed_paths: []}} = Durable.inspect_execution(c.jido, ref)
  end

  test "invalid limits do not start work or accept input", c do
    signal = input()
    assert {:ok, %{ref: ref, waits: [wait]} = saved} = Durable.start(c.jido, Decision, input())
    approval = Jido.Signal.new!("component.approved", %{}, source: "/test")

    for limit <- [0, -1, 1.0, nil, :all] do
      opts = [max_components: limit]
      assert {:error, %Jido.Error.ValidationError{}} = Durable.start(c.jido, Chain, signal, opts)
      assert {:error, %Jido.Error.ValidationError{}} = Durable.resume(c.jido, ref, opts)
      assert {:error, %Jido.Error.ValidationError{}} = Durable.signal(c.jido, ref, wait.id, approval, opts)
    end

    assert {:ok, ^saved} = Durable.status(c.jido, ref)
    assert {:ok, %{inputs: []}} = Durable.inspect_execution(c.jido, ref)
    refute_received {:entered, _}
  end

  defp input(first \\ 1), do: Jido.Signal.new!("component.start", %{first: first}, source: "/test")
end
