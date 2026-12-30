Code.require_file("example.ex", __DIR__)

alias Jido.Examples.BidRound
alias Jido.Persistence

{:ok, job, []} = BidRound.open("compile")
IO.inspect(BidRound.result(job), label: "Invited workers")

{:ok, job, []} = BidRound.bid(job, "ash", 8)
{:ok, job, []} = BidRound.bid(job, "cedar", 5)
{:ok, saved} = Persistence.snapshot(job)
{:ok, restored} = Persistence.restore(saved)
IO.inspect(restored.state.bids, label: "Restored bids")

{:error, :duplicate_sender} = BidRound.bid(restored, "ash", 1)
IO.puts("Rejected the second bid from ash. The original price is #{restored.state.bids["ash"]}.")
{:error, %{details: %{reason: :negative_cost}}} = BidRound.bid(restored, "birch", -1)
IO.inspect(BidRound.result(restored), label: "After the negative bid")

{:ok, complete, []} = BidRound.bid(restored, "birch", 5)
{:winner, worker, cost} = BidRound.result(complete)
IO.puts("#{worker} wins at #{cost} after the retry.")
