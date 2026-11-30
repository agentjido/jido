defmodule Jido.Examples.BoundedIteration do
  @moduledoc "Local repair state is separate from the Agent's committed state."

  use Jido.Agent, name: "workflow_iteration_agent"

  state do
    schema Zoi.object(%{result: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{})},
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/workflow"

    route "workflow.iteration", Jido.Examples.BoundedIteration.Pipeline, as: :repair
  end
end

defmodule Jido.Examples.BoundedIteration.Repair do
  @moduledoc false

  use Jido.Flow,
    name: "workflow_iteration_repair",
    schema:
      Zoi.object(
        %{
          current: Zoi.object(%{missing: Zoi.integer(), repairs: Zoi.integer()}, unrecognized_keys: :preserve),
          repair_size: Zoi.integer() |> Zoi.min(1)
        },
        unrecognized_keys: :preserve
      )

  flow do
    step "normalize", params <- input() do
      {:ok, %{missing: params.current.missing - params.repair_size, repairs: params.current.repairs}}
    end

    step "record", current <- result("normalize") do
      {:ok, %{current | repairs: current.repairs + 1}}
    end

    output result("record")
  end
end

defmodule Jido.Examples.BoundedIteration.Pipeline do
  @moduledoc "A while loop validates each replacement state and permits at most three repairs."

  @state_schema Zoi.object(
                  %{
                    missing: Zoi.integer() |> Zoi.min(0),
                    repairs: Zoi.integer() |> Zoi.min(0)
                  },
                  unrecognized_keys: :preserve
                )

  use Jido.Flow,
    name: "workflow_iteration",
    schema:
      Zoi.object(
        %{
          missing: Zoi.integer() |> Zoi.min(0),
          repair_size: Zoi.integer() |> Zoi.min(1) |> Zoi.default(1)
        },
        unrecognized_keys: :preserve
      ),
    output_schema:
      Zoi.object(
        %{
          result:
            Zoi.object(
              %{
                iterations: Zoi.integer() |> Zoi.min(0),
                state: @state_schema
              },
              unrecognized_keys: :preserve
            )
        },
        unrecognized_keys: :preserve
      )

  flow do
    iterate "repair" do
      state @state_schema, initial: %{missing: input(:missing), repairs: 0}

      flow Jido.Examples.BoundedIteration.Repair
      params %{current: state(), repair_size: input(:repair_size)}

      update body_result()
      while state(:missing) > 0
      max_iterations 3
    end

    output %{result: result("repair")}
  end
end
