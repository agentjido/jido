defmodule Jido.Regulator do
  @moduledoc """
  Declares reusable checks and optional repairs. Each target is an ordinary
  Action or Flow module. Omit `every` for a one-shot pack.

      defmodule MyApp.GithubControls do
        use Jido.Regulator

        every :timer.minutes(15)
        mode :enforce

        control :branch_protection do
          check GitHub.CheckBranchProtection
          fix GitHub.SetBranchProtection
          params branch: "main", approvals: 2
        end
      end

      defmodule MyApp.Watcher do
        use Jido.Agent, name: "watcher", plugins: [Jido.Plugin.Regulator]

        regulate MyApp.GithubControls
      end

  See `Jido.Plugin.Regulator` for live authority and inspection. Use only
  trusted definitions and read-only checks. A check returns a map with a
  boolean `:compliant`, optional nonempty evidence map and optional guidance
  string. A repair and its verification require evidence.
  Keep evidence portable and free of secrets. A fix receives the
  same params and the check result in `context.regulator`. Make the write
  conditional on that observation and return `{:error, :conflict}` if it
  changed. Targets must complete without effects or handoffs.
  """
  alias Jido.Regulator.{DSL, Evaluation}

  use Spark.Dsl, default_extensions: [extensions: [DSL]]

  @impl true
  def handle_before_compile(_opts) do
    quote do
      @regulator_definition Jido.Regulator.DSL.lower!(@spark_dsl_config)
      @doc "Returns the static control pack."
      def __regulator__, do: @regulator_definition
    end
  end

  @doc "Returns the Joi output schema for a check Action or Flow."
  @spec check_schema() :: Jido.Joi.schema()
  def check_schema, do: Evaluation.check_schema()

  @doc """
  Runs one pass without an AgentServer. Returns the last report for each
  control. Only a trusted host can grant writes with `allow: [name: FixModule]`.
  A pass attempts each fix at most once. The caller owns limits across calls.
  """
  @spec run(module(), keyword()) :: map()
  def run(pack, opts \\ []) do
    opts = Keyword.validate!(opts, [:context, :allow])
    config = pack.__regulator__() |> DSL.normalize() |> Jido.Error.unwrap!()

    with :ok <- DSL.verify(config),
         :ok <- Evaluation.validate_options(config.controls, opts) do
      config
      |> Evaluation.run(%{}, opts)
      |> Map.new(fn {name, state} -> {name, state.last} end)
    else
      {:error, reason} -> raise reason
    end
  end
end
