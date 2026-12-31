defmodule Jido.Examples.AI.ProfileClient do
  @moduledoc "Return the profile from the actual offline request for inspection."
  @behaviour Jido.AI.InferenceClient
  alias Jido.Examples.Support.OfflineInferenceClient, as: Offline

  @impl true
  def generate_text(model, context, options) do
    [
      %{role: :system},
      %{role: :system, content: [%{text: profile}]},
      %{role: :user, content: [%{text: "What changed?"}]}
    ] = context.messages

    Offline.generate_text(model, context, Keyword.put(options, :offline_response, profile))
  end

  for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks), name != :generate_text do
    args = Macro.generate_arguments(arity, __MODULE__)
    @impl true
    defdelegate unquote(name)(unquote_splicing(args)), to: Offline
  end
end
