defmodule InlineConsumer.Bound do
  @moduledoc false
  use InlineConsumer.Host
  alias Integer, as: Number

  @offset 1
  action "bound",
         :bound,
         value <- var!(value) * 2,
         schema: Jido.Joi.object(%{value: Jido.Joi.integer()}),
         output_schema: Jido.Joi.object(%{message: Jido.Joi.string()}),
         context: ctx do
    {:ok, %{message: ctx.prefix <> private_helper(value + @offset)}}
  end

  defp private_helper(value), do: decorate(Number.to_string(value))
end

defmodule InlineConsumer.DeclarationHooks do
  @moduledoc false
  defmacro __before_compile__(_env) do
    quote do
      action "late_first", :callback, %{value: value}, context: ctx do
        {:ok, %{message: ctx.prefix <> private_helper(value + 1)}}
      end

      action "late_second", :callback, %{value: value}, context: ctx do
        {:ok, %{message: ctx.prefix <> private_helper(value + 2)}}
      end
    end
  end
end

defmodule InlineConsumer.Callback do
  @moduledoc false
  use InlineConsumer.Host
  @before_compile InlineConsumer.DeclarationHooks

  action "callback", :callback, %{value: value},
    schema: Jido.Joi.object(%{value: Jido.Joi.integer() |> Jido.Joi.default(4)}),
    output_schema: Jido.Joi.object(%{message: Jido.Joi.string()}),
    context: ctx do
    {:ok, %{message: ctx.prefix <> private_helper(value)}}
  end

  defp private_helper(value), do: decorate(Integer.to_string(value))
end
