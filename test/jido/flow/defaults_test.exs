defmodule Jido.Flow.DefaultsTest do
  use Covenant.Case, component: "jido.flow", async: true
  @moduletag obligation: "jido.flow.I12"

  defmodule ConfiguredFlow do
    use Jido.Flow,
      name: "configured_flow",
      schema:
        Jido.Joi.object(
          %{
            input: Jido.Joi.string(),
            ambiguous: Jido.Joi.union([Jido.Joi.any(), Jido.Joi.enum([:safe])]),
            mode: Jido.Joi.enum([:fast, :safe]),
            modes: Jido.Joi.list(Jido.Joi.enum([:fast, :safe])),
            mode_or_modes:
              Jido.Joi.union([
                Jido.Joi.enum([:fast, :safe]),
                Jido.Joi.list(Jido.Joi.enum([:fast, :safe])),
                Jido.Joi.list(Jido.Joi.list(Jido.Joi.enum([:fast, :safe])))
              ]),
            retries: Jido.Joi.integer(gte: 0, lte: 3),
            nested:
              Jido.Joi.object(
                %{
                  enabled: Jido.Joi.boolean(),
                  mode: Jido.Joi.enum([:fast, :safe]) |> Jido.Joi.optional(),
                  modes: Jido.Joi.list(Jido.Joi.enum([:fast, :safe])) |> Jido.Joi.optional()
                },
                unrecognized_keys: :error
              )
          },
          unrecognized_keys: :error
        )

    flow do
      step "done", input <- input(:input) do
        {:ok, %{input: input}}
      end

      output result("done")
    end
  end

  defmodule OpenFlow do
    use Jido.Flow, name: "open_flow", schema: Jido.Joi.map()

    flow do
      step "done", params <- input() do
        {:ok, params}
      end

      output result("done")
    end
  end

  defmodule AtomFlow do
    use Jido.Flow,
      name: "atom_defaults_flow",
      schema:
        Jido.Joi.object(%{
          kind: Jido.Joi.atom(),
          label: Jido.Joi.enum(["draft", "final"]),
          settings: Jido.Joi.object(%{level: Jido.Joi.integer()}) |> Jido.Joi.optional(),
          tags: Jido.Joi.list(Jido.Joi.string()) |> Jido.Joi.optional()
        })

    flow do
      step "done", params <- input() do
        {:ok, params}
      end

      output result("done")
    end
  end

  defmodule AmbiguousFlow do
    use Jido.Flow,
      name: "ambiguous_defaults_flow",
      schema: Jido.Joi.object(%{:mode => Jido.Joi.string(), "mode" => Jido.Joi.string()})

    flow do
      step "done", params <- input() do
        {:ok, params}
      end

      output result("done")
    end
  end

  test "normalizes partial defaults with the selected Flow schema" do
    assert {:ok, %{retries: 2, nested: %{enabled: true}}} =
             Jido.Flow.normalize_defaults(
               %{"retries" => 2, "nested" => %{"enabled" => true}},
               ConfiguredFlow
             )

    assert {:ok, %{label: "open"}} =
             Jido.Flow.normalize_defaults(%{label: "open"}, OpenFlow)
  end

  test "encodes and decodes defaults through the same Flow schema" do
    defaults = %{
      mode: :safe,
      modes: [:fast, :safe],
      retries: 2,
      nested: %{enabled: true, mode: :fast}
    }

    assert {:ok,
            %{
              "mode" => "safe",
              "modes" => ["fast", "safe"],
              "retries" => 2,
              "nested" => %{"enabled" => true, "mode" => "fast"}
            } = encoded} =
             Jido.Flow.encode_defaults(defaults, ConfiguredFlow)

    assert {:ok, ^defaults} = Jido.Flow.decode_defaults(encoded, ConfiguredFlow)
  end

  test "returns the exact invalid default path" do
    assert {:error, %Jido.Error.ValidationError{details: %{path: [:nested, :enabled]}}} =
             Jido.Flow.normalize_defaults(%{nested: %{enabled: "not-boolean"}}, ConfiguredFlow)

    assert {:error, %Jido.Error.ValidationError{details: %{path: ["unknown"]}}} =
             Jido.Flow.normalize_defaults(%{"unknown" => true}, ConfiguredFlow)
  end

  test "refuses a default that would change type after loading" do
    for input <- ["safe", :safe] do
      assert Jido.Flow.normalize_defaults(%{ambiguous: input}, ConfiguredFlow) ==
               {:ok, %{ambiguous: input}}
    end

    assert {:error, %Jido.Error.ValidationError{details: %{path: [:ambiguous]}}} =
             Jido.Flow.encode_defaults(%{ambiguous: "safe"}, ConfiguredFlow)

    assert {:ok, %{"ambiguous" => "safe"} = document} =
             Jido.Flow.encode_defaults(%{ambiguous: :safe}, ConfiguredFlow)

    assert {:ok, %{ambiguous: :safe}} = Jido.Flow.decode_defaults(document, ConfiguredFlow)
  end

  test "decoding improper arrays returns structured validation errors" do
    for {defaults, path} <- [
          {%{modes: ["safe" | :tail]}, [:modes]},
          {%{nested: %{enabled: true, modes: ["safe" | :tail]}}, [:nested]},
          {%{mode_or_modes: ["safe" | :tail]}, [:mode_or_modes]},
          {%{mode_or_modes: [["safe"], ["safe" | :tail]]}, [:mode_or_modes]}
        ] do
      assert {:error, %Jido.Error.ValidationError{details: %{path: ^path}}} =
               Jido.Flow.decode_defaults(defaults, ConfiguredFlow)
    end

    assert {:ok, %{mode_or_modes: [:safe]}} =
             Jido.Flow.decode_defaults(%{"mode_or_modes" => ["safe"]}, ConfiguredFlow)

    assert {:ok, %{mode_or_modes: [[:safe]]}} =
             Jido.Flow.decode_defaults(%{"mode_or_modes" => [["safe"]]}, ConfiguredFlow)
  end

  test "rejects non-portable defaults after schema validation" do
    assert {:error, %Jido.Error.ValidationError{details: %{path: [:value]}}} =
             Jido.Flow.normalize_defaults(%{value: self()}, OpenFlow)
  end

  test "rejects an open field whose atom key would change on load" do
    assert {:error, %{details: %{code: :ambiguous_default, path: ["config", :debug]}}} =
             Jido.Flow.encode_defaults(%{"config" => %{debug: true}}, OpenFlow)
  end

  test "rejects open defaults with duplicate JSON field names" do
    assert {:error,
            %Jido.Error.ValidationError{
              details: %{code: :duplicate_field, path: ["mode"]}
            }} = Jido.Flow.encode_defaults(%{:mode => :safe, "mode" => "fast"}, OpenFlow)
  end

  test "rejects invalid, duplicate, and unknown field keys with their codes" do
    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow default field is invalid",
              details: %{code: :invalid_field, path: ["1"]}
            }} = Jido.Flow.normalize_defaults(%{1 => true}, ConfiguredFlow)

    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow default field is present more than once",
              details: %{code: :duplicate_field, path: ["retries"]}
            }} = Jido.Flow.normalize_defaults(%{:retries => 1, "retries" => 2}, ConfiguredFlow)

    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow default field is unknown",
              details: %{code: :unknown_field, path: ["extra"]}
            }} = Jido.Flow.decode_defaults(%{"extra" => "safe", "mode" => "safe"}, ConfiguredFlow)
  end

  test "rejects a Flow schema with field names that collide as strings" do
    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow input schema contains ambiguous field names",
              details: %{code: :ambiguous_schema, path: []}
            }} = Jido.Flow.normalize_defaults(%{}, AmbiguousFlow)
  end

  test "decodes atom fields to existing atoms and keeps string enums" do
    assert {:ok, %{"kind" => "fast", "label" => "draft"} = document} =
             Jido.Flow.encode_defaults(%{kind: :fast, label: "draft"}, AtomFlow)

    assert Jido.Flow.decode_defaults(document, AtomFlow) == {:ok, %{kind: :fast, label: "draft"}}

    assert Jido.Flow.decode_defaults(%{"kind" => :already_atom}, AtomFlow) ==
             {:ok, %{kind: :already_atom}}

    unknown = "jido_defaults_test_atom_that_does_not_exist"

    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow default does not match its input schema",
              details: %{code: :invalid_value, path: [:kind]}
            }} = Jido.Flow.decode_defaults(%{"kind" => unknown}, AtomFlow)
  end

  test "decoding values of the wrong container type reports the field path" do
    assert {:error, %Jido.Error.ValidationError{details: %{code: :invalid_value, path: [:settings]}}} =
             Jido.Flow.decode_defaults(%{"settings" => "high"}, AtomFlow)

    assert {:error, %Jido.Error.ValidationError{details: %{code: :invalid_value, path: [:tags]}}} =
             Jido.Flow.decode_defaults(%{"tags" => "one"}, AtomFlow)
  end

  test "rejects improper lists and list values that change after storage" do
    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow defaults must contain portable data",
              details: %{code: :non_portable_default, path: ["items"]}
            }} = Jido.Flow.normalize_defaults(%{"items" => [1 | 2]}, OpenFlow)

    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow default changes value after storage",
              details: %{code: :ambiguous_default, path: ["items", 1]}
            }} = Jido.Flow.encode_defaults(%{"items" => [1, :two]}, OpenFlow)

    assert {:error, %Jido.Error.ValidationError{details: %{code: :ambiguous_default, path: ["b", :c]}}} =
             Jido.Flow.encode_defaults(%{"a" => 1, "b" => %{c: 2}}, OpenFlow)
  end

  test "rejects duplicate JSON field names nested in a list" do
    assert {:error,
            %Jido.Error.ValidationError{
              message: "Flow default field is present more than once",
              details: %{code: :duplicate_field, path: ["items", 0, "a"]}
            }} = Jido.Flow.encode_defaults(%{"items" => [%{:a => 1, "a" => 2}]}, OpenFlow)
  end

  test "rejects non-module targets" do
    for target <- [nil, true, "configured_flow", %{}, Does.Not.Exist, __MODULE__] do
      assert {:error,
              %Jido.Error.ValidationError{
                message: "Flow defaults require a Flow module",
                details: %{code: :invalid_target, path: []}
              }} = Jido.Flow.normalize_defaults(%{}, target)
    end
  end

  test "rejects invalid subjects and non-object schemas" do
    assert {:error, %Jido.Error.ValidationError{}} =
             Jido.Flow.normalize_defaults([], ConfiguredFlow)

    assert {:error, %Jido.Error.ValidationError{}} =
             Jido.Flow.normalize_defaults(%{}, String)
  end
end
