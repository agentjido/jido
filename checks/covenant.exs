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
      nil -> Command.mix(~w(test.contracts), :test)
      dir -> Command.mix(["covenant.check", "--no-run", "--results-dir", dir], :test)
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
