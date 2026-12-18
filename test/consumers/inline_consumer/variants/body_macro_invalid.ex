defmodule InlineConsumer.BodyMacro do
  @moduledoc false
  defmacro increment(value), do: quote(do: missing_inline_body_function(unquote(value)))
end
