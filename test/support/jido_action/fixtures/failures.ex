defmodule Jido.Test.Action.Fixtures.Actions.AtomValidationAction do
  @moduledoc false
  @behaviour Jido.Action
  def validate_params(_params), do: {:error, :bad_params}
  def validate_output(output), do: {:ok, output}
  def run(params, _context), do: {:ok, params}
end

defmodule Jido.Test.Action.Fixtures.Actions.StacktraceValidationAction do
  @moduledoc false
  @behaviour Jido.Action

  def validate_params(%{mode: :input}), do: raise_from_input_validator()
  def validate_params(params), do: {:ok, params}

  def validate_output(%{mode: :output}), do: raise_from_output_validator()
  def validate_output(output), do: {:ok, output}

  def run(params, _context), do: {:ok, params}

  def raise_from_input_validator, do: raise("input validator stacktrace probe")
  def raise_from_output_validator, do: raise("output validator stacktrace probe")
end

defmodule Jido.Test.Action.Fixtures.Actions.ErrorAction do
  @moduledoc false
  use Jido.Action, name: "error_action"

  def run(%{error_type: :validation}, _context), do: {:error, "Validation error"}

  def run(%{error_type: :argument}, _context) do
    raise ArgumentError, message: "Argument error"
  end

  def run(%{error_type: :runtime}, _context) do
    raise RuntimeError, message: "Runtime error"
  end

  def run(%{error_type: :custom}, _context), do: raise("Custom error")
  def run(%{error_type: :throw}, _context), do: throw("Action threw an error")
  def run(_params, _context), do: {:error, "Action failed"}
end

defmodule Jido.Test.Action.Fixtures.Actions.InvalidOutput do
  @moduledoc false
  use Jido.Action,
    name: "invalid_output",
    description: "Returns invalid output for validation tests",
    schema: Jido.Joi.object(%{value: Jido.Joi.integer()}),
    output_schema: Jido.Joi.object(%{value: Jido.Joi.integer()})

  def run(%{value: value}, _context), do: {:ok, %{value: Integer.to_string(value)}}
end

defmodule Jido.Test.Action.Fixtures.Actions.TupleErrorAction do
  @moduledoc false
  use Jido.Action, name: "tuple_error_action"

  def run(_params, _context), do: {:error, {:bad, :tuple}}
end

defmodule Jido.Test.Action.Fixtures.InvalidOutput do
  @moduledoc false
  use Jido.Action,
    name: "iterator_invalid_output",
    schema: Jido.Joi.object(%{count: Jido.Joi.integer(), index: Jido.Joi.integer()}),
    output_schema: Jido.Joi.object(%{count: Jido.Joi.integer()})

  @impl true
  def run(_params, _context), do: {:ok, %{count: "bad"}}
end
