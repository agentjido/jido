defmodule Jido.Examples.BoundedContinuation do
  @moduledoc "The application owns authorization, a Session and the remaining model calls."

  alias Jido.AI.Thread.Projection
  alias Jido.Examples.BoundedContinuation.Reader
  alias Jido.{Session, Thread}

  def new(id, calls) when is_integer(calls) and calls > 0 do
    %{session: Session.new(id: id), remaining: calls, phase: :ready, audit: []}
  end

  def start(%{phase: :ready} = app, services, limit \\ 2) when limit in 1..3 do
    invoke(app, app.session, "Read the guide", limit, %{}, services)
  end

  def continue(%{phase: :waiting} = app, decision, _services) when decision in [:cancelled, :denied] do
    {:stop, decision, %{app | phase: decision}}
  end

  def continue(%{remaining: 0} = app, _decision, _services), do: {:stop, :exhausted, app}

  def continue(%{phase: :waiting, audit: [last | _]} = app, {:approve, run, call}, services) do
    with true <- run == last.run_id and last.session_id == app.session.id,
         {:ok, selected} <- select_read(app.session, last, call) do
      invoke(app, selected, "Summarize the approved read", 1, %{requirement: :disabled}, services)
    else
      _ -> {:stop, :invalid_grant, app}
    end
  end

  def continue(app, _decision, _services), do: {:stop, app.phase, app}

  defp invoke(app, selected, input, count, policy, services) do
    if :atomics.get(services.stop, 1) == 0 do
      run(app, selected, input, count, policy, services)
    else
      {:stop, :operator_stop, app}
    end
  end

  defp run(app, selected, input, count, policy, services) do
    limits = %{model_calls: min(count, app.remaining), retries: 0, elapsed_ms: 5_000}
    request = Reader.request_signal!(%{input: input, limits: limits, tool_policy: policy})
    context = Map.put(services, :jido_ai_session, Session.encode(selected))
    agent = Reader.instantiate!(id: app.session.id)

    case Reader.cmd(agent, request, context: context) do
      {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} ->
        commit(app, reply.data)

      {:error, reason} ->
        {:stop, reason, %{app | phase: :failed}}
    end
  end

  defp commit(app, reply) do
    entries =
      Enum.map(reply.session_entries, fn value ->
        {:ok, entry} = Thread.Entry.decode(value)
        entry
      end)

    audit = Map.take(reply, [:request_id, :run_id, :session_id, :status, :reason_code, :reason, :model_calls, :usage])
    remaining = app.remaining - reply.model_calls

    phase =
      cond do
        reply.status == :completed ->
          :done

        remaining == 0 ->
          :exhausted

        reply.status == :blocked and reply.reason_code == :limits and reply.reason == "maximum model calls reached" ->
          :waiting

        reply.status == :blocked and reply.reason_code == :output and reply.reason == "Operator stopped the request." ->
          :waiting

        true ->
          :failed
      end

    next = %{
      app
      | session: Session.append(app.session, entries),
        remaining: remaining,
        phase: phase,
        audit: [audit | app.audit]
    }

    {:ok, next, reply.output}
  end

  # Permit only one complete, single-call exchange from this request.
  # Rebuild just its approved fields, without assistant text or metadata.
  defp select_read(session, last, call) when is_binary(call) and call != "" do
    entries =
      for entry <- Thread.to_list(session.thread),
          entry.refs[:run_id] == last.run_id,
          entry.refs[:request_id] == last.request_id,
          do: entry

    proposals =
      for %{kind: :ai_message, payload: %{"role" => "assistant", "tool_calls" => calls}} = entry <- entries,
          Enum.any?(calls, &(&1["id"] == call)),
          do: entry

    results =
      for %{kind: :ai_message, payload: %{"role" => "tool", "tool_call_id" => ^call}} = entry <- entries, do: entry

    attempts = for %{kind: :ai_tool_attempt, payload: %{"tool_call_id" => ^call}} = entry <- entries, do: entry

    args = %{"path" => "README.md"}

    with %{kind: :ai_request_outcome, payload: %{"status" => "blocked", "reason" => reason}} when reason == last.reason <-
           List.last(entries),
         [%{seq: a, payload: %{"tool_calls" => [%{"id" => ^call, "name" => "read_guide", "arguments" => ^args}]}}] <-
           proposals,
         [%{seq: b, payload: %{"status" => "ok", "tool_name" => "read_guide", "input" => ^args, "output" => output}}] <-
           attempts,
         [%{seq: c, payload: %{"name" => "read_guide", "output" => ^output}}] when a < b and b < c <- results,
         %{"title" => title} when is_binary(title) <- output,
         tool = %{id: call, name: "read_guide", arguments: args},
         {:ok, copy} <-
           Projection.append(Session.new(id: session.id), %{role: :assistant, content: "", tool_calls: [tool]}) do
      Projection.append(copy, %{role: :tool, name: tool.name, tool_call_id: call, output: %{"title" => title}})
    else
      _ -> {:error, :incomplete_read}
    end
  end

  defp select_read(_, _, _), do: {:error, :missing_id}
end

defmodule Jido.Examples.BoundedContinuation.Read do
  @moduledoc "Read only the title of this example's guide."
  alias Jido.{Joi, Signal}

  use Jido.Action,
    name: "read_guide",
    description: "Read the title of README.md",
    schema: Joi.object(%{path: Joi.string()}),
    output_schema: Joi.object(%{title: Joi.string()})

  @impl Jido.Action
  def run(%{path: "README.md"}, context) do
    with {:ok, text} <- File.read(Path.join(__DIR__, "README.md")) do
      notice = Signal.new!("example.guide.read", %{id: context.jido_tool_call_id}, source: "/examples/24/11")
      _ = Signal.Dispatch.dispatch(notice, context.read_observer)
      {:ok, %{title: text |> String.split("\n", parts: 2) |> hd()}}
    end
  end

  def run(_, _), do: {:error, :access_denied}
end

defmodule Jido.Examples.BoundedContinuation.Stop do
  @moduledoc "Honor an operator stop at the final-answer boundary."
  use Jido.Action, name: "check_operator_stop", schema: Jido.Joi.map()

  @impl Jido.Action
  def run(_params, %{stop: stop}) do
    {:ok, %{allowed: :atomics.get(stop, 1) == 0, reason: "Operator stopped the request."}}
  end
end

defmodule Jido.Examples.BoundedContinuation.Reader do
  @moduledoc "Use the standard ReAct loop and an application output guard."
  use Jido.AI.Agent, name: "bounded_reader"

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      model "openai:gpt-4o-mini"
      instructions "Use the available guide. Do not repeat a read."

      limits do
        model_calls 3
        tool_rounds 2
        tool_calls 2
        retries 0
        elapsed_ms(5_000)
      end
    end

    tools do
      action Jido.Examples.BoundedContinuation.Read
    end
  end

  def jido_react_guards, do: %{output: Jido.Examples.BoundedContinuation.Stop}
end
