defmodule Jido.Durable.InspectionTest do
  use Covenant.Case, component: "jido.durable.debugging", async: true, group: :jido_ecto_repo

  alias Jido.{Durable, Signal}
  alias Jido.Persistence.{Ecto, Store}
  alias Jido.Test.Persistence.{EctoRepo, EctoSupport}

  @instance __MODULE__.Instance
  @secret "private-approval-value"

  defmodule Load do
    use Jido.Action, name: "inspection_load"
    @impl true
    def run(params, _), do: {:ok, params}
  end

  defmodule Order do
    use Jido.Flow, name: "inspection_order"

    flow do
      step "load", action: Load, params: %{id: input(:id)}

      selection "decision" do
        await "approved", event: "order.approved", match: %{id: result("load", :id)}
        timer "expired", after_ms: 100
      end

      output %{order: result("load"), decision: result("decision")}
    end
  end

  defmodule Reviews do
    use Jido.Flow, name: "inspection_reviews"

    flow do
      await "legal", event: "review.done"
      await "ops", event: "review.done"
      output %{legal: result("legal"), ops: result("ops")}
    end
  end

  defmodule Schema do
    use Elixir.Ecto.Migration
    def up, do: Jido.Persistence.Ecto.Migration.up(version: 3)
  end

  for layout <- [:file, :native, :packed] do
    @tag obligation: "jido.durable.debugging.I1", tmp_dir: true
    test "restart preserves confirmed paths and receipt identity on #{layout}", c do
      persistence = storage(unquote(layout), c.tmp_dir)
      start_instance(persistence)

      for {time, winner} <- [{1099, "approved"}, {1100, "expired"}, {1101, "expired"}] do
        {:ok, %{ref: ref, waits: [wait]}} = Durable.start(@instance, Order, signal("order.start"), now: 1000)
        assert {:ok, snapshot} = Durable.inspect_execution(@instance, ref)
        assert snapshot.state == :waiting
        assert snapshot.confirmed_paths == [["load"]]
        assert [%{id: id, path: ["decision"], options: [_, %{deadline: 1100}]}] = snapshot.waits
        assert id == wait.id
        refute inspect(snapshot) =~ @secret
        restart(persistence)
        assert {:ok, ^snapshot} = Durable.inspect_execution(@instance, ref)
        approved = signal("order.approved")
        assert {:ok, %{state: :completed}} = Durable.signal(@instance, ref, id, approved, now: time)
        assert {:ok, _} = Durable.signal(@instance, ref, id, approved, now: time + 1)
        restart(persistence)
        assert {:ok, saved} = Durable.inspect_execution(@instance, ref)
        assert saved.revision > snapshot.revision
        assert saved.state == :completed
        assert saved.waits == []
        assert saved.confirmed_paths == [["decision"], ["load"]]
        assert saved.inputs == [%{id: approved.id, wait_id: id, accepted_at: time}]
        assert [%{selected: ^winner, wait_id: ^id, input_id: input_id, resolved_at: resolved}] = saved.resolutions
        assert resolved == min(time, 1100)
        assert input_id == if(winner == "approved", do: approved.id)
        refute inspect(saved) =~ @secret
      end
    end
  end

  @tag obligation: "jido.durable.debugging.I1"
  test "input receipts remain associated with the addressed wait" do
    start_instance({Jido.Persistence.ETS, table: __MODULE__})
    {:ok, %{ref: ref, waits: [legal, ops]}} = Durable.start(@instance, Reviews, signal("start"))
    done = signal("review.done")
    assert {:ok, _} = Durable.signal(@instance, ref, legal.id, done)
    assert {:ok, view} = Durable.inspect_execution(@instance, ref)
    assert Enum.map(view.waits, & &1.id) == [ops.id]
    assert Enum.map(view.resolutions, & &1.wait_id) == [legal.id]
    assert {:error, %{details: %{reason: :conflicting_input_id}}} = Durable.signal(@instance, ref, ops.id, done)
    assert {:ok, ^view} = Durable.inspect_execution(@instance, ref)
  end

  @tag obligation: "jido.durable.debugging.I1"
  test "bad checkpoints stay distinct from a missing execution or changed code" do
    start_instance({Jido.Persistence.ETS, table: __MODULE__})
    {:ok, %{ref: ref}} = Durable.start(@instance, Order, signal("start"))
    {:ok, config} = Jido.Persistence.resolve_config(:inherit, @instance)

    key =
      "jido:execution:v3:" <> Base.url_encode64(:erlang.term_to_binary(Durable.Ref.execution_id(ref)), padding: false)

    {:ok, _, token} = Store.read(config.store, key)
    :ok = Store.compare_and_swap(config.store, key, token, "broken")
    assert {:error, :invalid_execution_checkpoint} = Durable.inspect_execution(@instance, ref)
  end

  @tag obligation: "jido.durable.debugging.I1"
  test "an Action upgrade leaves a diagnostic header and blocks resume" do
    start_instance({Jido.Persistence.ETS, table: __MODULE__})
    module = __MODULE__.Versioned
    on_exit(fn -> unload(module) end)
    compile_action(module, 1)

    flow =
      Jido.Flow.new!(%{
        name: "inspection_upgrade",
        components: [
          %{kind: :timer, name: "wait", after_ms: 100},
          %{kind: :step, name: "work", action: module, needs: ["wait"]}
        ],
        output: Jido.Flow.Ref.result("work")
      })

    {:ok, %{ref: ref}} = Durable.start(@instance, flow, signal("start"), now: 0)
    {:ok, original} = Durable.inspect_execution(@instance, ref)
    unload(module)
    compile_action(module, 2)

    assert {:ok, header} = Durable.inspect_execution(@instance, ref)

    assert header == %{
             ref: ref,
             revision: original.revision,
             fingerprint: original.fingerprint,
             compatibility: :execution_definition_changed
           }

    assert {:error, :execution_definition_changed} = Durable.status(@instance, ref)
    assert {:error, :execution_definition_changed} = Durable.result(@instance, ref)
    assert {:error, :execution_definition_changed} = Durable.resume(@instance, ref, now: 100)

    unload(module)
    compile_action(module, 1)
    assert {:ok, ^original} = Durable.inspect_execution(@instance, ref)
    assert {:ok, %{state: :completed}} = Durable.resume(@instance, ref, now: 100)
    assert {:ok, %{"version" => 1}} = Durable.result(@instance, ref)
  end

  defp compile_action(module, version) do
    Code.compile_quoted(
      quote do
        defmodule unquote(module) do
          use Jido.Action, name: "inspection_versioned"
          @impl true
          def run(_, _), do: {:ok, %{"version" => unquote(version)}}
        end
      end
    )
  end

  defp unload(module) do
    :code.purge(module)
    :code.delete(module)
  end

  defp storage(:file, dir), do: {Jido.Persistence.File, path: dir}

  defp storage(layout, dir) do
    start_supervised!({EctoRepo, EctoSupport.repo_start_options(Path.join(dir, "lab.sqlite3"))})
    Elixir.Ecto.Migrator.up(EctoRepo, 1, Schema, log: false)
    store = {Ecto, repo: EctoRepo}

    if layout == :native,
      do: [store: store, execution_layout: :native],
      else: [store: store, direct_execution_layout: :packed]
  end

  defp start_instance(persistence) do
    start_supervised!({Jido, name: @instance, namespace: "inspection", persistence: persistence}, id: @instance)
  end

  defp restart(persistence) do
    :ok = stop_supervised(@instance)
    start_instance(persistence)
  end

  defp signal(event), do: Signal.new!(event, %{id: @secret}, source: "/inspection")
end
