defmodule Jido.AI.Browser.Fetch do
  @moduledoc "Reads a page within the Agent and host allowlists."

  use Jido.Action,
    id: "jido.ai/browser/fetch",
    name: "web_fetch",
    description: "Read the text of a web page and return its final URL.",
    schema: Zoi.object(%{url: Zoi.string()}, unrecognized_keys: :preserve),
    output_schema: Zoi.map(unrecognized_keys: :preserve)

  @impl true
  def run(%{url: url}, context), do: Jido.AI.Browser.fetch(url, context)
end
