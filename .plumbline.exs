defmodule Jido.Plumbline.CovenantContracts do
  @moduledoc false
  @behaviour Plumbline.Plugin
  alias Plumbline.{Check, Command}

  # Every active obligation has a passing tagged test and no dangling reference.
  @impl true
  def check, do: Check.new!(:required, "covenant.contracts", equals: 0, requires: ["test"])

  @impl true
  def command do
    case System.get_env("JIDO_PLUMBLINE_RESULTS") do
      nil ->
        Command.mix(~w(test.contracts), :test)

      dir ->
        # Plumbline also runs the offline property cases. Covenant writes its
        # coverage report beside the contracts, so keep this variant local.
        contracts = Path.join(dir, "contracts")
        File.cp_r!(Covenant.contracts_dir(), contracts)
        Command.mix(["covenant.check", "--no-run", "--results-dir", dir, "--contracts", contracts], :test)
    end
  end
end

defmodule Jido.Plumbline.CovenantAlignment do
  @moduledoc false
  @behaviour Plumbline.Plugin
  alias Plumbline.{Check, Command}

  # Each Covenant component owns modules from one Reach layer.
  @impl true
  def check, do: Check.new!(:required, "covenant.align", equals: 0)

  @impl true
  def command, do: Command.mix(~w(jido.covenant.align), :test)
end

[
  :jido,
  # The offline property and fuzz proofs join the shared test run. Live and
  # service suites stay opt-in.
  {:test_suite,
   offline_proofs: [
     files: [
       "test/property/jido_expr/expression_contract_test.exs",
       "test/property/jido_joi/adapter_parity_test.exs"
     ],
     include: [:offline_proof],
     min: 2
   ]},
  Jido.Plumbline.CovenantContracts,
  Jido.Plumbline.CovenantAlignment
]
