defmodule Jido.Test.Distribution do
  @moduledoc false

  # Start the name server before concurrent peers try to register. A successful
  # daemon launch does not mean its socket is ready. Never retry a peer boot.
  def ensure_epmd! do
    unless ready?() do
      case System.cmd("epmd", ["-address", "127.0.0.1", "-daemon"], stderr_to_stdout: true) do
        {_, 0} -> Jido.Test.Eventually.eventually(&ready?/0, timeout: 5_000)
        {output, status} -> raise "epmd failed to start (#{status}): #{output}"
      end
    end

    :ok
  end

  defp ready?, do: match?({:ok, _}, :erl_epmd.names({127, 0, 0, 1}))
end
