defmodule Jido.Test.InvalidCall do
  @moduledoc false

  import ExUnit.Assertions, only: [assert_raise: 2, assert_raise: 3]

  # These calls intentionally violate a public function's input contract.
  # Dispatch the supplied MFA at runtime so the test can check the exception.
  def assert_rejected(exception, {module, function, args}) do
    assert_raise exception, fn -> apply(module, function, args) end
  end

  def assert_rejected(exception, message, {module, function, args}) do
    assert_raise exception, message, fn -> apply(module, function, args) end
  end
end
