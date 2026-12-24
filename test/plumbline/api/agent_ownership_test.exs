# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.AgentOwnershipTest do
  use Plumbline.APICase, async: true

  public_api Jido.AgentOwnership do
    @struct agent_address: :required,
            fence: :required,
            owner_address: :required,
            request_id: :required
    @type t() :: %Jido.AgentOwnership{
            agent_address: Jido.Agent.Address.t(),
            fence: String.t(),
            owner_address: Jido.Agent.Address.t(),
            request_id: String.t()
          }
  end
end
