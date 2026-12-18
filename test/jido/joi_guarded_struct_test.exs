Code.require_file("../support/joi_adapter_case.exs", __DIR__)

if Version.match?(System.version(), "~> 1.20") do
  defmodule Jido.Joi.GuardedStructTest do
    use Covenant.Case, component: "jido.joi.adapter", async: true
    alias Jido.Joi
    @moduletag obligation: "jido.joi.adapter.I1"

    defmodule Query do
      use GuardedStruct

      guardedstruct do
        field(:name, String.t(), enforce: true, derives: "sanitize(trim) validate(string, min_len=2)")
        field(:active, boolean(), default: false)
        field(:note, String.t())

        sub_field :address, struct(), enforce: true do
          field(:city, String.t(), enforce: true, derives: "validate(string, min_len=2)")
        end
      end
    end

    @input %{name: " Ada ", address: %{city: "Oslo"}}
    @expected %{name: "Ada", address: %{city: "Oslo"}, active: false}

    test "the imported schema keeps the builder values and is stable on repeated parses" do
      schema = Joi.from!(Joi.GuardedStruct, Query)
      assert {:ok, @expected} = Joi.parse(schema, @input)
      assert {:ok, @expected} = Joi.parse(schema, @expected)
      assert {:ok, @expected} = Joi.parse(schema, JSON.decode!(JSON.encode!(@input)), coerce: true)
    end

    defmodule Scalars do
      use GuardedStruct

      guardedstruct enforce: true, authorized_fields: true do
        field(:name, :string, derives: "validate(string)")
        field(:count, :integer, derives: "validate(integer)")
        field(:active, :boolean, derives: "validate(boolean)")
      end
    end

    defmodule Bad do
      use GuardedStruct

      guardedstruct do
        sub_field :inner, struct() do
          field(:date, Date.t())
        end
      end
    end

    defmodule Unsafe do
      use GuardedStruct

      guardedstruct do
        field(:name, String.t(), derives: "sanitize(capitalize)")
      end
    end

    defmodule InvalidDefault do
      use GuardedStruct

      guardedstruct do
        sub_field :address, struct() do
          field(:city, :string, default: " X ", derives: "sanitize(trim) validate(string, min_len=2)")
        end
      end
    end

    defmodule ValidDefault do
      use GuardedStruct

      guardedstruct do
        field(:city, :string, default: " Oslo ", derives: "sanitize(trim) validate(string, min_len=2)")
      end
    end

    test "checks default values after trimming and reports the declaration path" do
      assert {:error, reason} = Joi.from(Joi.GuardedStruct, InvalidDefault)
      assert reason =~ "[:address, :city]"
      assert reason =~ "default"
      schema = Joi.from!(Joi.GuardedStruct, ValidDefault)
      assert {:ok, %{city: "Oslo"} = result} = Joi.parse(schema, %{})
      assert {:ok, ^result} = Joi.parse(schema, result)
    end

    defmodule Lookup do
      use Jido.Action,
        name: "guarded_lookup",
        schema: Joi.from!(Joi.GuardedStruct, Query),
        output_schema: Joi.from!(Joi.GuardedStruct, Query)

      @impl true
      def run(params, context) do
        send(context.owner, {:ran, params})
        {:ok, params}
      end
    end

    test "the native Zoi scalar contract holds for both type spellings" do
      Joi.AdapterCase.check_scalars!(Joi.from!(Joi.GuardedStruct, Scalars))
    end

    test "rejects unsupported declarations at the source path" do
      assert {:error, reason} = Joi.from(Joi.GuardedStruct, Bad)
      assert reason =~ "[:inner, :date]"
      assert {:error, reason} = Joi.from(Joi.GuardedStruct, Unsafe)
      assert reason =~ "unsupported derive"
      assert {:error, _} = Joi.from(Joi.GuardedStruct, String)
      assert {:error, _} = Joi.from(Joi.GuardedStruct, Query, coerce: true)
    end

    test "invalid fields keep paths without exposing values" do
      schema = Lookup.schema()
      input = %{name: " ", address: %{city: "x"}}
      assert {:error, errors} = Joi.parse(schema, input)
      assert Enum.sort(Enum.map(errors, &{&1.path, &1.code})) == [{[:address, :city], :min_len}, {[:name], :min_len}]
      assert {:error, %Jido.Error.ValidationError{}} = Lookup.validate_output(input)
      assert {:error, _} = Jido.Exec.run(Lookup, input, %{owner: self()})
      refute_received {:ran, _}

      for invalid <- [%{}, %{name: "Ada"}, Map.put(@input, :extra, 1), put_in(@input, [:address, :extra], 1)] do
        assert {:error, _} = Joi.parse(schema, invalid)
      end
    end

    test "coercion must not hide explicit nulls or duplicate keys" do
      schema = Lookup.schema()

      for {input, path} <- [
            {Map.put(@input, :note, nil), [:note]},
            {Map.put(@input, :active, nil), [:active]},
            {Map.put(@input, "name", "Bob"), [:name]},
            {put_in(@input, [:address, "city"], "Paris"), [:address, :city]}
          ] do
        assert {:error, [%{path: ^path}]} = Joi.parse(schema, input, coerce: true)
      end
    end

    test "rejects transforms in stored schemas at any depth" do
      for schema <- [Lookup.schema(), Joi.object(%{query: Lookup.schema()})] do
        assert {:error, _} = Joi.validate_stored_schema(schema)
        assert {:error, [%{code: :joi_invalid_stored_schema}]} = Joi.initialize(schema, %{})
        assert {:error, [%{code: :joi_invalid_stored_schema}]} = Joi.validate(schema, %{})
      end
    end

    defp pop_order(wire), do: update_in(wire, ["properties", "address"], &Map.delete(&1, "propertyOrdering"))

    test "Action authoring and AI tools agree on the wire shape and final values" do
      alias Jido.AI.Toolset
      assert {:ok, [tool]} = Toolset.definitions([Lookup])
      schema = Lookup.authoring_contract()["input_schema"]
      assert schema == Lookup.authoring_contract()["output_schema"]
      # ReqLLM adds presentation order to the same object contracts.
      wire = ReqLLM.Schema.to_json(tool.parameter_schema)
      assert wire["propertyOrdering"] == ~w(active address name note)
      assert wire["properties"]["address"]["propertyOrdering"] == ["city"]
      assert schema == wire |> Map.delete("propertyOrdering") |> pop_order()
      assert Enum.sort(schema["required"]) == ["address", "name"]
      assert schema["additionalProperties"] == false
      assert get_in(schema, ["properties", "address", "required"]) == ["city"]
      call = %{id: "lookup", name: Lookup.name(), arguments: JSON.decode!(JSON.encode!(@input))}
      assert {:ok, %{params: @expected}} = Toolset.resolve_call([Lookup], call)
      assert {:ok, @expected} = Jido.Exec.run(Lookup, @expected, %{owner: self()})
      assert_received {:ran, @expected}
      assert {:error, _} = Toolset.resolve_call([Lookup], %{call | arguments: %{}})
    end
  end
else
  defmodule Jido.Joi.MissingGuardedStructTest do
    use ExUnit.Case, async: true

    test "native Joi is available and missing GuardedStruct has an installation hint" do
      assert {:ok, 1} = Jido.Joi.parse(Jido.Joi.integer(), 1)
      assert {:error, reason} = Jido.Joi.from(Jido.Joi.GuardedStruct, String)
      assert reason =~ "add :guarded_struct"
    end
  end
end
