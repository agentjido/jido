defmodule Jido.Examples.AI.CapabilityPreflight do
  @moduledoc "Checks an application model profile before one offline model call."

  use Jido.Flow,
    name: "examples_ai_capability_preflight",
    schema:
      Zoi.object(
        %{
          model: Zoi.string() |> Zoi.min(1),
          profile: Zoi.map(unrecognized_keys: :preserve),
          prompt: Zoi.string() |> Zoi.min(1),
          required: Zoi.list(Zoi.enum([:text, :image_input, :structured_output, :tools]))
        },
        unrecognized_keys: :preserve
      ),
    output_schema:
      Zoi.object(
        %{
          checked: Zoi.list(Zoi.atom()),
          model: Zoi.string(),
          output: Zoi.string()
        },
        unrecognized_keys: :preserve
      )

  flow do
    step "preflight",
      action: Jido.Examples.AI.CapabilityPreflight.Check,
      params: %{
        model: input(:model),
        profile: input(:profile),
        required: input(:required)
      }

    step "generate",
      action: Jido.Examples.AI.CapabilityPreflight.Generate,
      params: %{
        checked: result("preflight", :checked),
        model: result("preflight", :model),
        prompt: input(:prompt)
      }

    output result("generate")
  end
end
