defmodule Jido.Instance.OptionsTest do
  use ExUnit.Case, async: false
  use Covenant.Case, component: "jido.instance", async: false

  alias Jido.Instance.Options

  @tag obligation: ["jido.instance.I1", "jido.instance.I4"]
  test "validation keeps exact defaults and accepts all boundary values" do
    name = unique_instance("defaults")
    assert {:ok, defaults} = Options.validate(name: name)
    assert defaults[:name] == name
    assert defaults[:max_tasks] == 1_000
    assert defaults[:persistence] == nil

    for max_tasks <- [0, :infinity], debug <- [nil, false, true, :verbose] do
      assert {:ok, validated} =
               Options.validate(
                 name: name,
                 otp_app: :jido,
                 namespace: "x",
                 debug: debug,
                 max_tasks: max_tasks,
                 agent_server: [turn_timeout: 10]
               )

      assert validated[:max_tasks] == max_tasks
      assert validated[:debug] == debug

      assert validated[:agent_server] == [turn_timeout: 10]
    end

    durable_defaults = [persistence: :inherit, idle_policy: :hibernate]

    assert {:ok, validated} =
             Options.validate(
               name: name,
               namespace: "options-test",
               persistence: Jido.Persistence.ETS,
               agent_server: durable_defaults
             )

    assert validated[:agent_server] == durable_defaults
  end

  @tag obligation: ["jido.instance.I1", "jido.instance.I4"]
  test "activation Turn limits require exact Addresses in this namespace and valid timeouts" do
    name = unique_instance("timeouts")
    address = Jido.Agent.Address.new!(namespace: "workers", id: "a")
    other = %{address | partition: "other"}
    limits = %{address => :infinity, other => 0}

    assert {:ok, opts} =
             Options.validate(name: name, namespace: "workers", activation: [turn_timeouts: limits])

    assert opts[:activation][:turn_timeouts] == limits
    assert opts[:activation][:idle_residency_timeout] == :timer.minutes(5)

    for invalid <- [
          nil,
          [],
          %{"a" => :infinity},
          %{%{address | namespace: "elsewhere"} => 1},
          %{%{address | partition: ""} => 1},
          %{address => -1},
          %{address => 1.5},
          %{address => nil}
        ] do
      assert {:error, error} =
               Options.validate(name: name, namespace: "workers", activation: [turn_timeouts: invalid])

      assert Jido.Error.code(error) == :jido_instance_invalid_config
      assert error.details.turn_timeouts == invalid
    end

    assert {:error, _} = Options.validate(name: name, activation: [turn_timeouts: limits])

    assert {:error, _} =
             Options.validate(name: name, namespace: "workers", activation: [turn_timeouts: limits, turn_timeouts: %{}])
  end

  @tag obligation: "jido.instance.I1"
  test "validation errors retain the rejected field" do
    name = unique_instance("invalid")

    invalid = [
      {:value, :invalid, :value, :invalid},
      {:unknown, [name: name, unknown: true], :keys, [:unknown]},
      {:name, [name: nil], :name, nil},
      {:otp_app, [name: name, otp_app: nil], :otp_app, nil},
      {:otp_app, [name: name, otp_app: "jido"], :otp_app, "jido"},
      {:namespace, [name: name, namespace: ""], :namespace, ""},
      {:debug, [name: name, debug: :trace], :debug, :trace},
      {:max_tasks, [name: name, max_tasks: -1], :max_tasks, -1}
    ]

    for {_case, opts, key, value} <- invalid do
      assert {:error, error} = Options.validate(opts)
      assert Jido.Error.code(error) == :jido_instance_invalid_config
      assert Map.has_key?(error.details, key)
      assert error.details[key] == value
    end

    assert {:error, persistence_error} =
             Options.validate(name: name, persistence: :not_an_adapter)

    assert Jido.Error.code(persistence_error) == :jido_instance_invalid_config
    assert Map.has_key?(persistence_error.details, :reason)

    assert {:error, inheritance_error} =
             Options.validate(
               name: name,
               agent_server: [persistence: :inherit, idle_policy: :hibernate]
             )

    assert Jido.Error.code(inheritance_error) == :jido_instance_invalid_config
    assert inheritance_error.details.persistence == nil
  end

  @tag obligation: "jido.instance.I1"
  test "validation rejects duplicate option keys" do
    name = unique_instance("duplicates")

    assert {:error, error} = Options.validate(name: name, name: unique_instance("other"))
    assert Jido.Error.code(error) == :jido_instance_invalid_config
    assert error.details.keys == [:name]
  end

  @tag obligation: "jido.instance.I1"
  test "definition validation rejects malformed, missing, unknown, and duplicate options" do
    malformed =
      assert_raise Jido.Error.ValidationError, fn ->
        Options.validate_definition!(:invalid)
      end

    assert Jido.Error.code(malformed) == :jido_instance_invalid_config
    assert malformed.details.value == :invalid

    missing =
      assert_raise Jido.Error.ValidationError, fn ->
        Options.validate_definition!(namespace: "missing")
      end

    assert Jido.Error.code(missing) == :jido_instance_invalid_config
    assert missing.details.otp_app == nil

    unknown =
      assert_raise Jido.Error.ValidationError, fn ->
        Options.validate_definition!(otp_app: :jido, unknown: true)
      end

    assert Jido.Error.code(unknown) == :jido_instance_invalid_config
    assert unknown.details.keys == [:unknown]

    duplicate =
      assert_raise Jido.Error.ValidationError, fn ->
        Options.validate_definition!(otp_app: :jido, namespace: "first", namespace: "second")
      end

    assert Jido.Error.code(duplicate) == :jido_instance_invalid_config
    assert duplicate.details.keys == [:namespace]
  end

  defp unique_instance(label) do
    String.to_atom("jido_options_#{label}_#{System.unique_integer([:positive])}")
  end
end
