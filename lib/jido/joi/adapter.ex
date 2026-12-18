defmodule Jido.Joi.Adapter do
  @moduledoc """
  Converts a trusted declaration to a static schema for `Jido.Joi.from/3`.

  Return a native Zoi schema or an error. Keep any parsing logic in the schema
  using named MFA effects. Document which constraints survive JSON export,
  which conversions can run repeatedly and whether stored values are safe.
  No adapter registration or runtime dispatch is required.
  """
  @callback schema(source :: term(), opts :: keyword()) :: {:ok, Zoi.schema()} | {:error, term()}
end
