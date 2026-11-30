defmodule Jido.AI.Browser.Search do
  @moduledoc "Searches for pages within the Agent and host allowlists."

  use Jido.Action,
    id: "jido.ai/browser/search",
    name: "search_web",
    description: "Find web pages and return their titles, URLs, and snippets.",
    schema: Zoi.object(%{query: Zoi.string()}, unrecognized_keys: :preserve),
    output_schema: Zoi.map(unrecognized_keys: :preserve)

  @impl true
  def run(%{query: query}, context), do: Jido.AI.Browser.search(query, context)
end
