defmodule Jido.Test.Flow.Authoring.Greeting.Normalize do
  use Jido.Action,
    name: "authoring_normalize_name",
    schema: Zoi.object(%{name: Zoi.string()}, unrecognized_keys: :preserve),
    output_schema: Zoi.object(%{name: Zoi.string()}, unrecognized_keys: :preserve)

  @impl true
  def run(%{name: name}, _context), do: {:ok, %{name: String.trim(name)}}
end

defmodule Jido.Test.Flow.Authoring.Greeting.Greet do
  use Jido.Action,
    name: "authoring_greet",
    schema: Zoi.object(%{name: Zoi.string()}, unrecognized_keys: :preserve),
    output_schema: Zoi.object(%{message: Zoi.string()}, unrecognized_keys: :preserve)

  @impl true
  def run(%{name: name}, %{prefix: prefix}), do: {:ok, %{message: prefix <> ", " <> name <> "!"}}
end

defmodule Jido.Test.Flow.Authoring.Greeting.Flow do
  use Jido.Flow,
    name: "authoring_greeting",
    schema: Zoi.object(%{name: Zoi.string()}, unrecognized_keys: :preserve),
    output_schema: Zoi.object(%{message: Zoi.string()}, unrecognized_keys: :preserve)

  flow do
    step "normalize",
      action: Jido.Test.Flow.Authoring.Greeting.Normalize,
      params: %{name: input(:name)}

    step "greet",
      action: Jido.Test.Flow.Authoring.Greeting.Greet,
      params: %{name: result("normalize", :name)}

    output result("greet")
  end
end
