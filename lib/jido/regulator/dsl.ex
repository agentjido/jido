defmodule Jido.Regulator.DSL.Entry do
  @moduledoc false
  defstruct [:name, :check, :fix, :params, :__spark_metadata__]

  @type t() :: %__MODULE__{
          name: atom() | nil,
          check: module() | nil,
          fix: module() | nil,
          params: term(),
          __spark_metadata__: Spark.Dsl.Entity.spark_meta() | nil
        }
end

defmodule Jido.Regulator.DSL do
  @moduledoc false
  alias Jido.Agent.Schema
  alias Jido.Regulator.DSL.Entry
  alias Spark.Dsl.Extension

  @control %Spark.Dsl.Entity{
    name: :control,
    target: Entry,
    args: [:name],
    schema: [
      name: [type: :atom, required: true],
      check: [type: :atom, required: true],
      fix: [type: :atom],
      params: [type: :any, default: %{}]
    ]
  }

  @section %Spark.Dsl.Section{
    name: :regulation,
    top_level?: true,
    entities: [@control],
    schema: [
      every: [type: :pos_integer],
      mode: [type: {:in, [:observe, :enforce]}, default: :observe]
    ]
  }
  use Spark.Dsl.Extension, sections: [@section]

  @spec lower!(map()) :: map()
  def lower!(dsl) do
    %{
      every: Extension.get_opt(dsl, [:regulation], :every),
      mode: Extension.get_opt(dsl, [:regulation], :mode, :observe),
      controls: Enum.map(Extension.get_entities(dsl, [:regulation]), &Map.take(&1, [:name, :check, :fix, :params]))
    }
    |> normalize()
    |> Jido.Error.unwrap!()
  end

  @spec normalize(term()) :: {:ok, map()} | {:error, term()}
  def normalize(config) do
    with {:ok, config} <- Schema.fields(config, [:every, :mode, :controls], %{mode: :observe, every: nil}),
         true <- config.mode in [:observe, :enforce],
         true <- is_nil(config.every) or config.every in 1..4_294_967_295,
         {:ok, controls} <- Schema.list(config[:controls], &control/1),
         true <- controls != [],
         :ok <- Schema.unique(controls, & &1.name) do
      {:ok, %{config | controls: controls}}
    else
      false -> Schema.authoring_error("Expected controls, a valid mode and an optional Timer interval")
      error -> error
    end
  end

  defp control(value) do
    with {:ok, item} <- Schema.fields(value, [:name, :check, :fix, :params], %{params: %{}, fix: nil}),
         :ok <- Schema.name(item[:name]),
         :ok <- Schema.name(item[:check]),
         :ok <- if(is_nil(item.fix), do: :ok, else: Schema.name(item.fix)),
         {:ok, params} <- Schema.attrs(item.params),
         :ok <- Schema.static(params) do
      if Enum.any?([:mode, :every, "mode", "every"], &Map.has_key?(params, &1)),
        do: Schema.authoring_error("Set mode and every on the pack, outside control params"),
        else: {:ok, %{item | params: params}}
    end
  end

  @spec verify(map()) :: :ok | {:error, term()}
  def verify(config) do
    with {:ok, _} <- Schema.list(config.controls, &verify_targets/1), do: :ok
  end

  defp verify_targets(item) do
    with :ok <- Jido.Instruction.validate(item.check),
         :ok <- if(is_nil(item.fix), do: :ok, else: Jido.Instruction.validate(item.fix)) do
      {:ok, item}
    end
  end
end

defmodule Jido.Regulator.DSL.Macros do
  @moduledoc false

  defmacro regulate(do: block) do
    pack = Module.concat(__CALLER__.module, InlineRegulator)

    quote do
      defmodule unquote(pack) do
        @moduledoc false
        use Jido.Regulator
        unquote(block)
      end

      unquote(install(pack))
    end
  end

  defmacro regulate(pack), do: install(pack)

  defp install(pack) do
    quote do
      if Jido.Plugin.Timer in @extensions do
        raise ArgumentError, "regulate installs Jido.Plugin.Timer. Remove the separate Timer declaration"
      end

      config = unquote(pack).__regulator__()
      if is_nil(config.every), do: raise(ArgumentError, "A live regulator requires every")

      __regulation__ do
        definition(config)
      end

      timer = Jido.Plugin.Regulator.timer(config.every)
      Jido.Agent.DSL.register_plugin!({Jido.Plugin.Timer, timer}, __ENV__)
    end
  end
end
