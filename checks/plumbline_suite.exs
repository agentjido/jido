defmodule Jido.Plumbline.Suite do
  @moduledoc false

  # Partitions of one Plumbline suite run must come from the same revision,
  # toolchain, compiled modules and test command. Each partition must report a
  # complete ExUnit suite, and no test may run in two partitions.
  @events "PLUMBLINE_EXUNIT "
  @shared ~w(revision otp elixir command beams)

  @doc "Return the combined test cases and exit code, or raise on any gap."
  @spec combine!([map()], pos_integer()) :: %{cases: [map()], exit_code: non_neg_integer()}
  def combine!(records, total) when is_integer(total) and total > 0 do
    indexes = records |> Enum.map(& &1["partition"]) |> Enum.sort()

    unless indexes == Enum.to_list(1..total) and Enum.all?(records, &(&1["partitions"] == total)),
      do: raise("Expected partitions 1..#{total} of #{total}. Found #{inspect(indexes)}.")

    for key <- @shared, length(Enum.uniq_by(records, & &1[key])) != 1 do
      raise "Partitions differ in #{key}. Combine only partitions of one run."
    end

    cases = Enum.flat_map(records, &cases!/1)

    duplicates =
      cases
      |> Enum.frequencies_by(&identity/1)
      |> Enum.filter(fn {_, count} -> count > 1 end)
      |> Enum.map(fn {{mod, name, _, file, _}, _} -> "#{file} #{mod} #{inspect(name)}" end)

    unless duplicates == [],
      do: raise("Tests ran in more than one partition: #{Enum.join(Enum.sort(duplicates), "; ")}")

    %{
      cases: Enum.sort_by(cases, &{&1["file"], &1["line"], &1["name"]}),
      exit_code: records |> Enum.map(& &1["exit_code"]) |> Enum.max()
    }
  end

  @doc "Encode cases as the one ExUnit record that Plumbline reads."
  @spec events([map()]) :: String.t()
  def events(cases), do: @events <> JSON.encode!(%{total: length(cases), cases: cases})

  defp cases!(%{"partition" => index, "output" => output, "exit_code" => code})
       when is_integer(code) and code >= 0 do
    with [json] <- for(@events <> json <- String.split(output, ~r/\R/), do: json),
         {:ok, %{"total" => total, "cases" => cases}} when is_list(cases) <- JSON.decode(json),
         true <- length(cases) == total do
      cases
    else
      _ -> raise "Partition #{index} has no complete ExUnit record. Check its job log."
    end
  end

  defp cases!(record),
    do: raise("Partition #{inspect(record["partition"])} has no output or exit code.")

  defp identity(row),
    do: {row["module"], row["name"], row["line"], row["file"], row["parameters"]}
end
