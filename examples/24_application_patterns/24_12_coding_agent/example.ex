defmodule Jido.Examples.CodingAgent do
  @moduledoc "The host presents one saved edit to an authenticated reviewer."

  alias Jido.Examples.CodingAgent.Editor

  def submit(server, services, elapsed_ms) do
    request =
      Editor.request_signal!(%{
        input: "Read the source and instructions. Fix Answer.value/0 and check the instructions again.",
        limits: %{elapsed_ms: elapsed_ms}
      })

    Jido.AgentServer.submit(server, request, context: services)
  end

  def proposal(root, %{turn_id: turn_id, waits: [wait]}, review) do
    # Read the current file to build the diff. The reviewer sees exactly the
    # proposal already in the wait. A decision carries no replacement bytes.
    with %{match: match} <- Enum.find(wait.options, &(&1.name == "approved")),
         true <- Map.take(review, Map.keys(match)) == match,
         [%{id: id, name: "edit_file", arguments: args}] when id == match.tool_call_id <- review.tool_calls,
         %{"path" => "lib/answer.ex" = path, "revision" => revision, "content" => content} when is_binary(content) <-
           args,
         {:ok, original} <- File.read(Path.join(root, path)),
         true <- revision(original) == revision do
      {:ok,
       %{
         path: path,
         revision: revision,
         diff: diff(original, content),
         target: {turn_id, wait.id},
         match: match,
         expires_at_ms: review.expires_at_ms
       }}
    else
      _ -> {:error, :stale_proposal}
    end
  end

  def decision(review, choice, actor) when choice in [:approved, :denied] and is_binary(actor) do
    data = Map.put(review.match, :actor_id, actor)
    Jido.Signal.new!("jido.ai.review.#{choice}", data, source: "/examples/24/12/review")
  end

  # This target queues the answer during activation and prevents a stale
  # decision from starting another Turn.
  def deliver(instance, address, review, decision) do
    Jido.call(instance, address, decision, resume_wait: review.target, timeout: 15_000)
  end

  def revision(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  defp diff(original, content) do
    List.myers_difference(String.split(original, "\n"), String.split(content, "\n"))
    |> Enum.flat_map(fn {kind, lines} ->
      prefix = Map.fetch!(%{eq: " ", del: "-", ins: "+"}, kind)
      Enum.map(lines, &(prefix <> &1))
    end)
    |> Enum.join("\n")
  end
end

defmodule Jido.Examples.CodingAgent.Read do
  @moduledoc "Read one file from the host's fixed project."
  alias Jido.Joi

  use Jido.Action,
    name: "read_file",
    description: "Read source or project instructions",
    schema: Joi.object(%{path: Joi.enum(["lib/answer.ex", "README.md"])}),
    output_schema: Joi.object(%{path: Joi.string(), revision: Joi.string(), content: Joi.string()})

  @impl true
  def run(%{path: path}, %{project: root}) do
    with {:ok, bytes} <- File.read(Path.join(root, path)) do
      {:ok, %{path: path, content: bytes, revision: Jido.Examples.CodingAgent.revision(bytes)}}
    end
  end
end

defmodule Jido.Examples.CodingAgent.Edit do
  @moduledoc "Apply only the reviewed replacement to the same version."
  alias Jido.Joi

  use Jido.Action,
    name: "edit_file",
    description: "Replace lib/answer.ex if its revision matches",
    schema: Joi.object(%{path: Joi.enum(["lib/answer.ex"]), revision: Joi.string(), content: Joi.string()}),
    output_schema: Joi.object(%{path: Joi.string(), status: Joi.enum(["written", "conflict"])})

  @impl true
  def run(%{path: path, revision: expected, content: content}, %{project: root}) do
    file = Path.join(root, path)

    # The fixture serializes writers. In production, use a conditional write
    # that checks the revision and writes the bytes in one storage operation.
    with {:ok, bytes} <- File.read(file) do
      if Jido.Examples.CodingAgent.revision(bytes) == expected do
        with :ok <- File.write(file, content), do: {:ok, %{path: path, status: "written"}}
      else
        {:ok, %{path: path, status: "conflict"}}
      end
    end
  end
end

defmodule Jido.Examples.CodingAgent.Editor do
  @moduledoc "Use stock ReAct, with one human decision per write."
  use Jido.AI.Agent, name: "offline_editor"

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      model "openai:gpt-4o-mini"
      instructions "Read before editing. Stop after a conflict."

      tool_policy do
        execution(:sequential)
        review(["edit_file"])
        review_scope(:call)
        on_denial(:continue)
      end

      limits do
        model_calls 3
        tool_rounds 2
        tool_calls 4
        retries 0
        elapsed_ms(45_000)
        total_tokens(2_000)
        total_cost(1.0)
      end
    end

    tools do
      action Jido.Examples.CodingAgent.Read
      action Jido.Examples.CodingAgent.Edit
    end
  end

  # Keep the most recent read of each file. The 512-byte allowance applies
  # only to read bodies, never to tool IDs or the canonical Thread.
  def jido_react_context(context, _attempt) do
    {messages, _} =
      context.messages
      |> Enum.reverse()
      |> Enum.map_reduce({%{}, 512}, &compact/2)

    %{context | messages: Enum.reverse(messages)}
  end

  defp compact(
         %{role: :tool, name: "edit_file", metadata: %{tool_output: %{"status" => "written", "path" => path}}} = msg,
         {seen, left}
       ) do
    {msg, {Map.put(seen, path, :replaced), left}}
  end

  defp compact(
         %{role: :tool, name: "read_file", metadata: %{tool_output: %{"path" => path, "content" => bytes}}} = msg,
         {seen, left} = state
       ) do
    case seen[path] do
      :replaced -> {summary(msg, path, "replaced"), state}
      :read when byte_size(bytes) > left -> {summary(msg, path, "older read"), state}
      _ -> {msg, {Map.put(seen, path, :read), left - byte_size(bytes)}}
    end
  end

  defp compact(msg, state), do: {msg, state}

  defp summary(msg, path, reason) do
    output = %{"path" => path, "omitted" => reason}
    ReqLLM.Context.tool_result_message(msg.name, msg.tool_call_id, output, Map.take(msg.metadata, [:jido]))
  end
end
