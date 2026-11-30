defmodule Jido.Examples.AI.Reasoning.TaskList do
  @moduledoc "Defines the permitted tasks, their stored values, and the progress reply."

  @titles %{
    "changes" => "List the release changes",
    "checks" => "Report the verification results",
    "release_notes" => "Check for release notes"
  }
  @task_id Zoi.enum(Map.keys(@titles))
  @tasks Zoi.list(
           Zoi.object(
             %{
               id: @task_id,
               title: Zoi.string(),
               status: Zoi.enum([:pending, :in_progress, :completed]),
               result: Zoi.string() |> Zoi.nullable()
             },
             unrecognized_keys: :preserve
           )
         )
         |> Zoi.max(3)

  def tasks_schema, do: @tasks

  def plan_schema do
    Zoi.object(%{"tasks" => Zoi.list(@task_id) |> Zoi.min(1) |> Zoi.max(3)}, unrecognized_keys: :error)
  end

  def task_titles, do: @titles

  def turn_output_schema do
    Zoi.object(
      %{
        state: Zoi.map(unrecognized_keys: :preserve),
        response:
          Zoi.object(%{tasks: @tasks, completed: Zoi.integer(gte: 0), total: Zoi.integer(gte: 0)},
            unrecognized_keys: :preserve
          )
      },
      unrecognized_keys: :preserve
    )
  end

  def turn_output(state) do
    %{
      state: state,
      response: %{
        tasks: state.tasks,
        completed: Enum.count(state.tasks, &(&1.status == :completed)),
        total: length(state.tasks)
      }
    }
  end
end
