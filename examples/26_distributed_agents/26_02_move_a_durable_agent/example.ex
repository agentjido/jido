defmodule Jido.Examples.DistributedAgents.DeskClient do
  @moduledoc "Send an approval once to the host selected after a controlled move."

  alias Jido.Examples.DistributedAgents.ApprovalDesk

  def approve(host, instance, address, request_id) do
    :erpc.call(host, Jido, :call, [instance, address, ApprovalDesk.approve(request_id)], 6_000)
  end
end
