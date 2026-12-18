defmodule Jido.Joi.AdapterTest do
  use Covenant.Case, component: "jido.joi.adapter", async: true
  alias Jido.Joi

  defmodule RangeAdapter do
    @behaviour Joi.Adapter
    @impl true
    def schema(:integer, opts), do: {:ok, Zoi.min(Zoi.integer(), Keyword.fetch!(opts, :min))}
    def schema(:invalid, _), do: {:ok, :not_a_schema}
    def schema(:dynamic, _), do: {:ok, Zoi.transform(Zoi.string(), &String.trim/1)}
    def schema(_, _), do: {:error, :unsupported}
  end

  @moduletag obligation: "jido.joi.adapter.I1"

  test "imports a native schema with static options" do
    expected = Zoi.min(Zoi.integer(), 3)
    assert {:ok, ^expected} = Joi.from(RangeAdapter, :integer, min: 3)
    assert Joi.from!(RangeAdapter, :integer, min: 3) === expected
    assert :ok = Joi.validate(expected, 4)
    assert {:error, _} = Joi.parse(expected, 2)
  end

  @tag :tmp_dir
  test "a declaration waits for an adapter in the same compilation", %{tmp_dir: dir} do
    consumer = Path.join(dir, "consumer.ex")
    provider = Path.join(dir, "provider.ex")
    adapter = Module.concat(__MODULE__, "Local#{System.unique_integer([:positive])}")
    declaration = Module.concat(adapter, Declaration)

    File.write!(provider, """
    defmodule #{inspect(adapter)} do
      @behaviour Jido.Joi.Adapter
      # Keep this module open until the compiler resolves optional dependencies.
      Code.ensure_compiled(#{inspect(adapter)}.Optional)
      @impl true
      def schema(:number, []), do: {:ok, Zoi.integer()}
    end
    """)

    File.write!(consumer, """
    defmodule #{inspect(declaration)} do
      @schema Jido.Joi.from!(#{inspect(adapter)}, :number)
      def schema, do: @schema
    end
    """)

    assert {:ok, _, _} = Kernel.ParallelCompiler.compile([provider, consumer], return_diagnostics: true)
    assert declaration.schema() === Joi.integer()
  end

  test "returns adapter errors and rejects invalid or dynamic schemas" do
    assert {:error, :unsupported} = Joi.from(RangeAdapter, :unsupported)
    assert_raise ArgumentError, ~r/unsupported/, fn -> Joi.from!(RangeAdapter, :unsupported) end
    for source <- [:invalid, :dynamic], do: assert({:error, _} = Joi.from(RangeAdapter, source))
    assert {:error, _} = Joi.from(MissingAdapter, :value)
    assert {:error, _} = Joi.from(String, :value)
    assert {:error, _} = Joi.from(RangeAdapter, :integer, [:bad])
  end
end
