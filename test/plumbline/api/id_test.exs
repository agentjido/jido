defmodule Jido.PublicAPI.IdTest do
  use Plumbline.APICase, async: true

  public_api Jido.Id do
    @spec compare_uuid7(uuid7(), uuid7()) :: comparison_result()
    @spec uuid7() :: uuid7()
    @spec uuid7?(term()) :: boolean()
    @spec uuid7_timestamp(uuid7()) :: timestamp()
    @spec uuid8(binary()) :: uuid8()
    @type comparison_result() :: :eq | :gt | :lt
    @type timestamp() :: non_neg_integer()
    @type uuid7() :: String.t()
    @type uuid8() :: String.t()
  end
end
