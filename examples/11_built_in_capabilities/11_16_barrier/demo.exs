Code.require_file("example.ex", __DIR__)

alias Jido.Examples.ReleaseGate
alias Jido.Persistence

receipts = %{}
{:ok, gate, []} = ReleaseGate.open_next(ReleaseGate.new!("package"), receipts)
{:ok, gate, []} = ReleaseGate.report(gate, 1, "build", :passed)
:no_release = ReleaseGate.record(gate, receipts)
IO.inspect(gate.state.checks, label: "Round 1 waits for test")
{:error, :duplicate_sender} = ReleaseGate.report(gate, 1, "build", :failed)
IO.puts("Rejected a second build report.")

{:ok, gate, []} = ReleaseGate.report(gate, 1, "test", :failed)
{:ok, saved} = Persistence.snapshot(gate)
{:ok, restored} = Persistence.restore(saved)
IO.inspect(ReleaseGate.release_key(restored), label: "Restored release key")
{:error, :release_not_recorded} = ReleaseGate.open_next(restored, receipts)
IO.puts("The host blocked round 2 until it recorded round 1.")

{:recorded, key, receipts} = ReleaseGate.record(restored, receipts)
IO.inspect(receipts[key], label: "Round 1 decision")
{:already_recorded, ^key, ^receipts} = ReleaseGate.record(restored, receipts)
IO.puts("The retry found the existing receipt.")

{:ok, gate, []} = ReleaseGate.open_next(restored, receipts)
{:error, :stale_round} = ReleaseGate.report(gate, 1, "test", :passed)
IO.puts("Round 2 opened. Rejected a late report from round 1.")
{:ok, gate, []} = ReleaseGate.report(gate, 2, "test", :passed)
{:ok, gate, []} = ReleaseGate.report(gate, 2, "build", :passed)
{:recorded, key, receipts} = ReleaseGate.record(gate, receipts)
IO.inspect(receipts[key], label: "Round 2 decision")
