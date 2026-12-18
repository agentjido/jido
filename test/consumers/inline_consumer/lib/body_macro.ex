defmodule InlineConsumer.BodyMacro do
  @moduledoc false
  defmacro increment(value), do: quote(do: unquote(value) + 1)
end
