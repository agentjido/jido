defmodule Jido.Examples.Actions.EffectsAsData.PrepareEmail do
  use Jido.Action,
    name: "example_action_prepare_email",
    schema:
      Zoi.object(
        %{
          message_id: Zoi.string() |> Zoi.min(1),
          recipient: Zoi.string() |> Zoi.min(1)
        },
        unrecognized_keys: :preserve
      ),
    output_schema: Zoi.object(%{status: Zoi.enum([:prepared])}, unrecognized_keys: :preserve)

  @impl true
  def run(%{message_id: id, recipient: recipient}, _context) do
    effect = %{kind: :deliver_email, message_id: id, recipient: recipient}
    {:ok, %{status: :prepared}, [effect]}
  end
end
