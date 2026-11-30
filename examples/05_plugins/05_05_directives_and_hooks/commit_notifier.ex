defmodule Jido.Examples.Plugins.CommitNotifier.Notify do
  @moduledoc "Requests one notification after a successful state commit."

  use Jido.Agent.Directive

  @schema Zoi.struct(
            __MODULE__,
            %{message: Zoi.string() |> Zoi.min(1)},
            coerce: true,
            unrecognized_keys: :error
          )

  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)
  def schema, do: @schema
end

defmodule Jido.Examples.Plugins.CommitNotifier.Plugin do
  @moduledoc "Owns a commit counter, a post-commit hook, and Notify dispatch."

  use Jido.Plugin, option_keys: [agent_server: [:observer]]

  alias Jido.Examples.Plugins.CommitNotifier.Notify

  @impl true
  def state_spec(_opts), do: {:notifications, Zoi.integer() |> Zoi.default(0)}

  @impl true
  def directives(_opts), do: [Notify]

  @impl true
  def reduce(reduction, _opts) do
    count = Enum.count(reduction.directives, &match?(%Notify{}, &1))
    {:ok, reduction.plugin_state + count}
  end

  @impl true
  def after_commit(_runtime, commit, opts) do
    send(Keyword.fetch!(opts, :observer), {
      :commit_hook,
      commit.turn_id,
      commit.state_version,
      commit.plugin_state
    })

    :ok
  end

  @impl true
  def dispatch(_runtime, %Notify{message: message}, context, opts) do
    send(Keyword.fetch!(opts, :observer), {
      :notification_dispatched,
      context.turn_id,
      context.state_version,
      context.plugin_state,
      message
    })

    :ok
  end
end

defmodule Jido.Examples.Plugins.CommitNotifier.Agent do
  @moduledoc "Commits a message before the Plugin notification runs."

  use Jido.Agent,
    name: "plugin_commit_notifier",
    plugins: [Jido.Examples.Plugins.CommitNotifier.Plugin]

  alias Jido.Examples.Plugins.CommitNotifier.Notify

  state do
    schema Zoi.object(%{last_message: Zoi.string() |> Zoi.default("")}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/plugins/commit-notifier"

    route "examples.plugins.commit_notifier.send", as: :send_notification do
      action %{message: message},
        schema: Zoi.object(%{message: Zoi.string()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | last_message: message}, [%Notify{message: message}]}
      end
    end
  end
end
