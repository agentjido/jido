Code.require_file("../../support/offline_inference_client.ex", __DIR__)
Code.require_file("support/profile_client.ex", __DIR__)
Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.AI.ResearcherTest do
  use ExUnit.Case, async: true

  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.AI.{ProfileClient, Researcher}

  test "the model receives Ada's persona without her private notes" do
    ada = Researcher.instantiate!(id: "ada-#{System.unique_integer([:positive])}")
    edit = Researcher.character_update_signal!(%{version: 1, changes: %{knowledge: [%{content: "private draft"}]}})
    assert {:error, _} = Researcher.cmd(ada, edit)
    assert {:ok, updated, []} = Researcher.cmd(ada, edit, context: %{allow_character_change: true})
    assert [%{content: "private draft"}] = updated.state.character.knowledge

    request = Researcher.request_signal!(%{input: "What changed?"})

    assert {:ok, _, [%{signal: reply}]} =
             Researcher.cmd(updated, request, context: %{jido_ai_inference_client: ProfileClient})

    assert reply.data.output =~ "Ada"
    assert reply.data.output =~ "Research scientist"
    assert reply.data.output =~ "Cite the evidence"
    refute reply.data.output =~ "private draft"
  end
end
