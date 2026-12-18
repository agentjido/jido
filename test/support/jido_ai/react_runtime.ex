defmodule Jido.Test.AI.ReActRuntime do
  @moduledoc false

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [start_supervised!: 2]

  alias Jido.AgentServer, as: Server
  alias Jido.Test.AI.SimpleAgent

  def run(agent, params, opts \\ []) do
    run_as(SimpleAgent, agent, params, opts)
  end

  def run_as(module, agent, params, opts \\ []) do
    signal = module.request_signal!(params)

    case module.cmd(agent, signal, opts) do
      {:ok, next_agent, [%Jido.Agent.Directive.Reply{signal: reply}]} ->
        {:ok, reply.data, next_agent}

      other ->
        other
    end
  end

  def response(model, context, text, id, usage \\ nil, finish_reason \\ :stop) do
    %ReqLLM.Response{
      id: id,
      model: model,
      context: context,
      finish_reason: finish_reason,
      message: ReqLLM.Context.assistant(text),
      usage: usage
    }
  end

  def tool_response(model, context, calls, id, usage \\ nil) do
    %ReqLLM.Response{
      id: id,
      model: model,
      context: context,
      finish_reason: :tool_calls,
      message: ReqLLM.Context.assistant("", tool_calls: calls),
      usage: usage
    }
  end

  def message_text(message), do: Enum.map_join(message.content, &(&1.text || ""))
  def roles(context), do: Enum.map(ReqLLM.Context.to_list(context), & &1.role)

  def start_persisted_agent(path, label, create_opts \\ [], module \\ SimpleAgent, store \\ Jido.Persistence.File) do
    suffix = System.unique_integer([:positive])
    instance = String.to_atom("jido_ai_runtime_#{label}_#{suffix}")
    namespace = "jido/ai/runtime/#{label}/#{suffix}"
    persistence = {store, path: path}
    id = "#{label}-agent"

    start_supervised!(
      {Jido, name: instance, namespace: namespace, persistence: persistence, agent_server: [turn_timeout: :infinity]},
      id: instance
    )

    address = Jido.Agent.Address.new!(namespace: namespace, id: id)

    assert {:ok, ^address} = Jido.create_agent(instance, address, module, create_opts)
    assert {:ok, server} = Jido.activate_agent(instance, address)

    assert :ok = Server.await_ready(server)
    {instance, server, persistence, address}
  end

  def waiting(server, attempts \\ 500)

  def waiting(_server, 0), do: flunk("Agent did not enter a review wait")

  def waiting(server, attempts) do
    case Server.status(server) do
      %Jido.AgentServer.Status{work_state: :waiting, waits: [wait]} ->
        wait

      _status ->
        Process.sleep(10)
        waiting(server, attempts - 1)
    end
  end

  def review_match(wait, name) do
    option = Enum.find(wait.options, &(&1.name == name))
    assert option
    assert is_binary(option.match.review_id)
    assert is_binary(option.match.request_id)
    assert is_binary(option.match.run_id)
    option.match
  end
end
