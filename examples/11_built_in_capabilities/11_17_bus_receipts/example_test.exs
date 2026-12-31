Code.require_file("example.ex", __DIR__)
Code.require_file("support/recovery.ex", __DIR__)

defmodule Jido.Examples.StockReceiptsTest do
  use ExUnit.Case, async: true

  alias Jido.Examples.StockReceipts

  @moduletag :integration
  @moduletag :example

  test "restore acknowledges the exact redelivery without another Action" do
    first = StockReceipts.add_signal!(%{units: 7})
    second = StockReceipts.add_signal!(%{units: 3})
    result = StockReceipts.Recovery.run(__MODULE__.Instance, first, second)
    [one, two] = result.records

    assert %{units: 7, bus_receipt: %{cursor: 1, record_id: ^one}} = result.checkpoint
    assert result.deliveries == [1, 1, 2]
    assert result.acks == [1, 2]
    assert result.actions == 2
    assert %{units: 10, bus_receipt: %{cursor: 2, record_id: ^two}} = result.final
    refute Process.whereis(__MODULE__.Instance)
  end

  test "publishing the same Signal twice creates two distinct stock additions" do
    first = StockReceipts.add_signal!(%{units: 7})
    result = StockReceipts.Recovery.run(__MODULE__.Instance, first, first)
    [one, two] = result.records

    assert one != two
    assert result.actions == 2
    assert result.final.units == 14
    assert result.acks == [1, 2]
  end
end
