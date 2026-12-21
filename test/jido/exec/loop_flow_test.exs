defmodule Jido.Exec.LoopFlowTest do
  use Covenant.Case, component: "jido.execution.action_boundary", async: true
  @moduletag obligation: ["jido.execution.action_boundary.I5", "jido.execution.action_boundary.I9"]

  alias Jido.Flow.Builder, as: Flow
  alias Jido.Flow.Ref
  alias Jido.Test.Flow.GeneratedCodec
  alias Runic.Workflow

  defmodule Speak do
    use Jido.Action, name: "speak"

    @impl true
    def run(%{item: :custom}, _),
      do: {:error, Jido.Error.validation_error("speaker", %{item_index: 100, item_id: "fake"})}

    def run(%{item: :pass, acc: state}, _), do: {:ok, state}
    def run(%{item: :fail}, _), do: {:error, Jido.Error.validation_error("missing speaker")}

    def run(%{item: speaker, acc: state}, _) do
      turns = state.turns ++ [speaker]
      {:ok, %{state | turns: turns, open: length(turns) < state.limit}}
    end
  end

  test "each speaker sees the last state and a pass leaves the accumulator intact" do
    trial = trial(turn())
    assert {:ok, %{iterations: 2, state: %{turns: [1, 2, 1, 2]}}} = Jido.Exec.run(trial, input(4))
    assert {:ok, %{iterations: 1, state: %{turns: [1, 2]}}} = Jido.Exec.run(trial, input(2))
    assert {:ok, %{iterations: 0}} = Jido.Exec.run(trial, %{input(1) | open: false})

    assert {:error, %{phase: :iterate_exhaustion, details: %{completed_iterations: 2}}} =
             Jido.Exec.run(trial, input(5))
  end

  test "failures retain the nested step, iteration and item" do
    assert {:error, %{details: details}} = Jido.Exec.run(trial(turn()), %{input(4) | jurors: [1, :fail]})
    assert details.node_path == ["cycles", "discussion", "speak"]
    assert details.iteration_index == 0
    assert details.item_index == 1
  end

  test "a nested reduce keeps the failing cell position" do
    row = Flow.new("row") |> Flow.reduce(:cells, Speak, over: Ref.input(:item), initial: %{}) |> Flow.build!()
    grid = Flow.new("grid") |> Flow.reduce(:rows, row, over: :rows, initial: %{}) |> Flow.build!()

    assert {:error, %{details: details}} = Jido.Exec.run(grid, %{rows: [[:pass, :fail]]})
    flat = Flow.new("flat") |> Flow.reduce(:rows, turn(), over: :rows, initial: %{}) |> Flow.build!()
    assert {:error, %{details: %{item_index: 0}}} = Jido.Exec.run(flat, %{rows: [:custom]})
    assert details.node_path == ["rows", "cells"]
    assert details.item_index == 1
  end

  test "inspection and identity include the steps in both bodies" do
    trial = trial(turn())
    assert {:ok, %{bodies: %{"cycles" => cycle}}} = Jido.Flow.explain(trial)
    assert cycle.bodies["discussion"].name == "turn"
    assert [%{name: "speak"}] = cycle.bodies["discussion"].components
    assert {:ok, identity} = Jido.Flow.semantic_identity(trial)
    assert {:ok, ^identity} = Jido.Flow.semantic_identity(trial(%{turn() | description: "New label"}))
    refute {:ok, identity} == Jido.Flow.semantic_identity(trial(turn(:reply)))
  end

  test "inline bodies cannot suspend or hide a malformed definition" do
    waiting = Flow.new("wait") |> Flow.timer(:delay, after_ms: 10) |> Flow.build!()
    assert {:error, %{details: %{reason: :nested_wait}}} = Jido.Exec.run(trial(waiting), input(4))

    invalid = %{turn() | components: %{"speak" => %{kind: :invalid}}}
    assert {:error, _} = Flow.new("bad") |> Flow.reduce(:discussion, invalid, over: :jurors) |> Flow.build()
    assert {:error, _} = Flow.new("bad") |> Flow.map(:discussion, turn(), over: :jurors) |> Flow.build()
  end

  test "the catalog codec and the Runic log preserve both bodies" do
    trial = trial(turn())
    assert {:ok, document, catalog} = GeneratedCodec.encode(trial)
    assert {:ok, ^trial} = GeneratedCodec.decode(document |> JSON.encode!() |> JSON.decode!(), catalog)
    rebuilt = trial |> Jido.Exec.Compiler.compile!() |> Workflow.build_log() |> Workflow.from_log()

    result =
      rebuilt
      |> Workflow.put_run_context(%{_global: %{}})
      |> Workflow.react_until_satisfied(Workflow.Fact.new(value: input(4)),
        scheduler_policies: [{:default, %{on_failure: :halt}}]
      )
      |> Workflow.results()

    assert %{result: %{iterations: 2, state: %{turns: [1, 2, 1, 2]}}} = result
  end

  defp input(limit), do: %{jurors: [1, :pass, 2], open: true, turns: [], limit: limit}

  defp turn(name \\ :speak), do: Flow.new("turn") |> Flow.step(name, Speak) |> Flow.build!()

  defp trial(turn) do
    cycle =
      Flow.new("cycle")
      |> Flow.reduce(:discussion, turn, over: :jurors, initial: Ref.input([]))
      |> Flow.build!()

    Flow.new("trial")
    |> Flow.iterate(:cycles, flow: cycle, while: Ref.state(:open), max_iterations: 2)
    |> Flow.build!()
  end
end
