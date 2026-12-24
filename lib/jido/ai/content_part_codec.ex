defmodule Jido.AI.ContentPartCodec do
  @moduledoc false

  alias ReqLLM.Message.ContentPart

  @spec encode(ContentPart.t()) :: map()
  def encode(%ContentPart{data: data} = part) when is_binary(data),
    do: part |> Map.from_struct() |> Map.put(:data, Base.encode64(data))

  def encode(%ContentPart{} = part), do: Map.from_struct(part)

  @spec restore(term()) :: ContentPart.t() | term()
  def restore(%{"type" => type, "data" => encoded} = part)
      when type in ["image", "file"] and is_binary(encoded) do
    with false <- req_llm_file?(part),
         {:ok, data} <- Base.decode64(encoded) do
      %ContentPart{
        type: if(type == "image", do: :image, else: :file),
        data: data,
        media_type: part["media_type"],
        filename: part["filename"],
        metadata: part["metadata"] || %{}
      }
    else
      _ -> part
    end
  end

  def restore(part), do: part

  # ReqLLM already handles file IDs and file data in these forms.
  defp req_llm_file?(part) do
    nested = part["file"] || part["document"] || part["source"]

    Enum.any?([part, nested], fn
      %{"file_id" => id} when is_binary(id) and id != "" -> true
      %{"file_data" => data} when is_binary(data) -> true
      _ -> false
    end)
  end
end
