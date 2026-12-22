defmodule Jido.Persistence.MixTaskTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Jido.Persistence
  alias Jido.Persistence.{Codec, Config, File}
  alias Jido.Test.AgentServer.Fixtures.CounterAgent
  alias Jido.Test.Persistence.CLIInstance, as: ConfiguredInstance

  defmodule UnpersistedInstance do
    use Jido, otp_app: :jido
  end

  test "inspect names each invalid argument set before reading a record" do
    instance = Atom.to_string(ConfiguredInstance)
    unpersisted = Atom.to_string(UnpersistedInstance)
    ets = ["--adapter", "Jido.Persistence.ETS"]

    for {argv, message} <- [
          {["stray"], ~s(invalid arguments: ["stray"])},
          {["--retries", "3"], ~s(invalid arguments: ["3", {"--retries", nil}])},
          {ets ++ ["--key", "a", "--key", "b"], "duplicate options: [:key]"},
          {ets ++ ["--key", "a", "--full", "--no-full"], "duplicate options: [:full]"},
          {["--key", "a"], "pass --instance or --adapter"},
          {["--instance", instance | ets], "pass only one of --instance or --adapter"},
          {["--instance", instance, "--path", "/tmp", "--codec", "json"],
           "--instance cannot be combined with [:codec, :path]"},
          {["--instance", "Jido.Test.NoSuchInstanceModule"], "module is not loaded: Jido.Test.NoSuchInstanceModule"},
          {["--instance", "String"], "not a Jido instance module: String"},
          {["--instance", unpersisted], "Jido instance persistence is not configured: #{unpersisted}"},
          {ets ++ ["--codec", "xml"], "unsupported codec: xml"},
          {ets ++ ["--table", "jido_test_no_such_table_atom"], "atom is not loaded: jido_test_no_such_table_atom"},
          {["--adapter", "Jido.Persistence.File"], "missing required --path"},
          {["--adapter", "Jido.Persistence.S3"],
           "pass --instance for Jido.Persistence.S3 so the tool can use its configured Store options"},
          {ets, "pass --key, or pass --namespace and --id with optional --partition"},
          {ets ++ ["--namespace", "orders"], "pass --key, or pass --namespace and --id with optional --partition"}
        ] do
      assert_raise Mix.Error, message, fn -> Mix.Tasks.Jido.Persistence.Inspect.run(argv) end
    end
  end

  test "file export refuses to replace an existing output and warns when it includes state" do
    path = Path.join(System.tmp_dir!(), "jido-mix-export-file-#{System.unique_integer([:positive])}")
    output = path <> ".jsonl"
    on_exit(fn -> Enum.each([path, output], &Elixir.File.rm_rf!/1) end)

    {:ok, config} = Config.open(store: {File, path: path}, codec: Codec.JSON)
    agent = CounterAgent.instantiate!(id: "file-exported-agent", state: %{count: 21})
    assert :ok = Persistence.save_agent(config, agent, namespace: "mix-export-file")

    argv = [
      "--adapter",
      "Jido.Persistence.File",
      "--path",
      path,
      "--codec",
      "json",
      "--prefix",
      "jido:agent:v3:",
      "--output",
      output
    ]

    stderr =
      capture_io(:stderr, fn ->
        assert capture_io(fn -> Mix.Tasks.Jido.Persistence.Export.run(argv ++ ["--include-state"]) end) =~
                 "exported 1 records"
      end)

    assert stderr =~ "WARNING: output includes full persisted Agent state"
    refute Elixir.File.read!(output) =~ "REDACTED"

    assert_raise Mix.Error, "output exists; pass --force to replace it: #{output}", fn ->
      Mix.Tasks.Jido.Persistence.Export.run(argv)
    end

    assert capture_io(fn -> Mix.Tasks.Jido.Persistence.Export.run(argv ++ ["--force"]) end) =~ "exported 1 records"
    assert Elixir.File.read!(output) =~ "REDACTED"
  end

  test "stdout export contains only JSONL records" do
    path = Path.join(System.tmp_dir!(), "jido-mix-export-#{System.unique_integer([:positive])}")
    on_exit(fn -> Elixir.File.rm_rf!(path) end)

    {:ok, config} = Config.open(store: {File, path: path}, codec: Codec.JSON)
    agent = CounterAgent.instantiate!(id: "exported-agent", state: %{count: 3})
    assert :ok = Persistence.save_agent(config, agent, namespace: "mix-export")

    Mix.Task.reenable("jido.persistence.export")

    output =
      capture_io(fn ->
        Mix.Tasks.Jido.Persistence.Export.run([
          "--adapter",
          "Jido.Persistence.File",
          "--path",
          path,
          "--codec",
          "json",
          "--prefix",
          "jido:agent:v3:",
          "--output",
          "-"
        ])
      end)

    lines = String.split(output, "\n", trim: true)
    assert [_] = lines
    assert Enum.all?(lines, &match?({:ok, %{"key" => _, "record" => _}}, JSON.decode(&1)))
    refute output =~ "exported 1 records"
  end

  test "exact inspection emits redacted JSON and does not start the configured instance" do
    :code.purge(ConfiguredInstance)
    :code.delete(ConfiguredInstance)
    refute Code.loaded?(ConfiguredInstance)

    config = Jido.Persistence.CLI.config!(instance: Atom.to_string(ConfiguredInstance))
    assert Code.loaded?(ConfiguredInstance)
    agent = CounterAgent.instantiate!(id: "inspected-agent", state: %{count: 8})
    assert :ok = Persistence.save_agent(config, agent, namespace: "mix-task-instance")
    address = Jido.Agent.Address.new!(namespace: "mix-task-instance", id: agent.id)

    refute Process.whereis(ConfiguredInstance)

    output =
      capture_io(fn ->
        Mix.Tasks.Jido.Persistence.Inspect.run([
          "--instance",
          Atom.to_string(ConfiguredInstance),
          "--key",
          Persistence.agent_key(address)
        ])
      end)

    assert {:ok, %{"key" => _, "record" => _}} = JSON.decode(String.trim(output))
    assert output =~ "REDACTED"
    refute output =~ "\"count\":8"
    refute Process.whereis(ConfiguredInstance)
    assert {:ok, _bytes, _condition} = Jido.Persistence.Store.read(config.store, Persistence.agent_key(address))
  end

  test "full exact inspection warns on stderr and returns full JSON" do
    path = Path.join(System.tmp_dir!(), "jido-mix-inspect-#{System.unique_integer([:positive])}")
    on_exit(fn -> Elixir.File.rm_rf!(path) end)

    {:ok, config} = Config.open(store: {File, path: path}, codec: Codec.JSON)
    agent = CounterAgent.instantiate!(id: "full-agent", state: %{count: 13})
    assert :ok = Persistence.save_agent(config, agent, namespace: "mix-inspect")
    address = Jido.Agent.Address.new!(namespace: "mix-inspect", id: agent.id)

    stderr =
      capture_io(:stderr, fn ->
        stdout =
          capture_io(fn ->
            Mix.Tasks.Jido.Persistence.Inspect.run([
              "--adapter",
              "Jido.Persistence.File",
              "--path",
              path,
              "--codec",
              "json",
              "--key",
              Persistence.agent_key(address),
              "--full"
            ])
          end)

        send(self(), {:inspect_stdout, stdout})
      end)

    assert_receive {:inspect_stdout, stdout}
    assert {:ok, %{"key" => _, "record" => _}} = JSON.decode(String.trim(stdout))
    assert stdout =~ "count"
    assert stderr =~ "WARNING: output includes full persisted data"
  end
end
