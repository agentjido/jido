defmodule Jido.PublicAPI.RegulatorTest do
  use Plumbline.APICase, async: true

  public_api Jido.Regulator do
    @function run: 1
    @spec check_schema() :: Jido.Joi.schema()
    @spec run(module(), keyword()) :: map()
  end
end
