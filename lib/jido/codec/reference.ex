defmodule Jido.Codec.Reference do
  @moduledoc """
  Encodes and decodes JSON-safe references to Catalog entries.

  Pass a `Jido.Catalog` or `:current` to `encode/2` and `decode/2`.
  `:current` uses the application-wide Catalog and raises if the Catalog
  is unavailable. See [Catalog references](portable-values-and-references.html#catalog-references)
  for examples.
  """

  alias Jido.Catalog
  alias Jido.Catalog.Error

  @doc """
  Returns `{:ok, %{"id" => id, "vsn" => vsn}}` for a registered target.

  A target without a registration returns `{:error, %Jido.Catalog.Error{}}`.
  """
  @spec encode(Catalog.source(), term()) ::
          {:ok, %{required(String.t()) => term()}} | {:error, Error.t()}
  def encode(catalog, target) do
    catalog = current(catalog)

    with {:ok, {id, vsn}} <- Catalog.reference(catalog, target),
         do: {:ok, %{"id" => id, "vsn" => vsn}}
  end

  @doc """
  Validates a reference map and returns the target for its exact ID and version.

  An invalid or unknown reference returns `{:error, %Jido.Catalog.Error{}}`.
  The caller checks that the resolved target is valid for its field.
  """
  @spec decode(Catalog.source(), term()) ::
          {:ok, term()} | {:error, Error.t()}
  def decode(catalog, document) do
    catalog = current(catalog)

    with {:ok, reference} <- parse(document),
         do: Catalog.resolve(catalog, reference)
  end

  @doc """
  Checks a map with exactly the string keys `"id"` and `"vsn"`.

  Returns `{:ok, {id, vsn}}` for a valid Catalog ID and positive integer
  version. Invalid input returns `{:error, %Jido.Catalog.Error{}}`.
  Use `decode/2` to resolve the reference against a Catalog.
  """
  @spec parse(term()) :: {:ok, Catalog.key()} | {:error, Error.t()}
  def parse(%{"id" => id, "vsn" => vsn} = reference) when map_size(reference) == 2,
    do: Catalog.validate_reference({id, vsn})

  def parse(%{} = reference) when not is_struct(reference) do
    fields = Map.keys(reference)

    field =
      case Enum.sort(fields -- ["id", "vsn"]) do
        [unknown | _rest] -> unknown
        [] -> if("id" in fields, do: "vsn", else: "id")
      end

    error("Catalog reference must contain only id and vsn", %{field: field})
  end

  def parse(_reference),
    do: error("Catalog reference must contain only id and vsn")

  defp current(:current), do: Jido.Codec.current_catalog!()
  defp current(%Catalog{} = catalog), do: catalog

  defp error(message, details \\ %{}),
    do: {:error, Error.exception(message: message, details: details)}
end
