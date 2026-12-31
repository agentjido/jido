# Run with elixir test/consumers/character_migration.exs from the Jido checkout.
# Use a separate VM per build so loaded modules cannot hide an old provider.
defmodule CharacterMigration do
  def verify! do
    dir = Path.join(System.tmp_dir!(), "character-consumer-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)

    try do
      File.write!(Path.join(dir, "verify.exs"), """
      defmodule Ada do
        use Jido.Character, defaults: %{name: "Ada", identity: %{role: "Researcher"}}
      end

      {:ok, ada} = Ada.new()
      {:ok, %{version: 2, identity: %{role: "Researcher"}} = next} = Ada.update(ada, %{identity: %{age: 42}})
      true = String.contains?(Ada.to_system_prompt(next), "Ada")
      """)

      project(dir, {:jido_character, "1.0.0"})
      mix(dir, ~w(deps.get))
      standalone = verify_owner(dir, "jido_character")

      project(dir, {:jido, path: Path.expand("../..", __DIR__)})
      mix(dir, ~w(deps.unlock --unused))
      mix(dir, ~w(deps.clean --unused))
      mix(dir, ~w(deps.get))
      core = verify_owner(dir, "jido")
      [] = standalone -- core
      IO.puts("Jido supplies the standalone Character modules exactly once.")
    after
      File.rm_rf!(dir)
    end
  end

  defp project(dir, dep) do
    File.write!(Path.join(dir, "mix.exs"), """
    defmodule CharacterConsumer.MixProject do
      use Mix.Project
      def project, do: [app: :character_consumer, version: "0.1.0", deps: [#{inspect(dep)}]]
    end
    """)
  end

  defp verify_owner(dir, app) do
    mix(dir, ~w(run verify.exs))
    beams = Path.wildcard(Path.join(dir, "_build/dev/lib/*/ebin/Elixir.Jido.Character*.beam"))
    [^app] = beams |> Enum.map(&Path.basename(Path.dirname(Path.dirname(&1)))) |> Enum.uniq()
    Enum.map(beams, &Path.basename/1)
  end

  defp mix(dir, args) do
    {_, 0} = System.cmd("mix", args, cd: dir, env: [{"MIX_ENV", "dev"}], into: IO.stream())
  end
end

CharacterMigration.verify!()
