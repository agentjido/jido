Code.require_file("example.ex", __DIR__)
Code.require_file("support/recovery.ex", __DIR__)

alias Jido.Examples.StockReceipts

first = StockReceipts.add_signal!(%{units: 7})
second = StockReceipts.add_signal!(%{units: 3})
result = StockReceipts.Recovery.run(StockReceipts.Demo, first, second)

IO.puts("Checkpoint has #{result.checkpoint.units} units and receipt #{result.checkpoint.bus_receipt.cursor}")
IO.inspect(result.deliveries, label: "Delivered cursors")
IO.inspect(result.acks, label: "Acknowledged cursors")
IO.puts("#{result.actions} Action starts, #{result.final.units} units in stock")
