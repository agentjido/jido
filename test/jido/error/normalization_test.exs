defmodule Jido.Error.NormalizationTest do
  use Covenant.Case, component: "jido.error", async: true

  alias Jido.Error
  alias Jido.Error.Internal.UnknownError

  @tag obligation: "jido.error.I1"
  test "constructors accept map options and keep their owned fields" do
    validation = Error.validation_error("Invalid", %{kind: :config, subject: :timeout})
    action = Error.validation_error("Bad action", %{kind: :action, subject: SomeAction})
    execution = Error.execution_error("Failed", %{phase: :planning, reason: :timeout})
    routing = Error.routing_error("No route", %{target: :agent, details: %{reason: :unknown}})
    timeout = Error.timeout_error("Timed out", %{timeout: 3_000, details: %{operation: :fetch}})
    internal = Error.internal_error("Unexpected", %{details: %{reason: :unknown}})

    assert {validation.kind, validation.subject} == {:config, :timeout}
    assert {action.kind, action.subject} == {:action, SomeAction}
    assert {execution.phase, execution.details} == {:planning, %{reason: :timeout}}
    assert {routing.target, routing.details} == {:agent, %{reason: :unknown}}
    assert {timeout.timeout, timeout.details} == {3_000, %{operation: :fetch}}

    assert internal.details == %{reason: :unknown}
  end

  @tag obligation: "jido.error.I1"
  test "all error modules normalize malformed details to an empty map" do
    errors = [
      Error.validation_error("Invalid", details: :invalid),
      Error.execution_error("Failed", details: :invalid),
      Error.routing_error("No route", details: :invalid),
      Error.timeout_error("Timed out", details: :invalid),
      Error.internal_error("Internal", details: :invalid),
      UnknownError.exception(message: "Unknown", details: :invalid)
    ]

    assert Enum.all?(errors, &(&1.details == %{}))
  end

  @tag obligation: ["jido.error.I3", "jido.error.I6"]
  test "unknown values use the exact defensive internal projection" do
    for {error, message} <- [
          {%{some: "data"}, "some"},
          {"plain string error", "plain string error"},
          {{:error, :unknown_reason}, ":unknown_reason"},
          {:some_error, ":some_error"},
          {500, "500"},
          {nil, "nil"},
          {%{message: "Error message"}, "Error message"}
        ] do
      projection = Error.to_map(error)

      assert Map.keys(projection) |> Enum.sort() == [:details, :message, :retryable?, :type]
      assert projection.type == :internal
      assert projection.message =~ message
      assert projection.details == %{}
      assert projection.retryable?
    end
  end

  @tag obligation: "jido.error.I3"
  test "projects the shared errors used by Action boundaries" do
    errors = [
      {%Jido.Error.ValidationError{message: "Bad input", details: %{}}, :validation_error},
      {%Jido.Error.ExecutionError{message: "Failed", details: %{}}, :execution_error},
      {%Jido.Error.TimeoutError{message: "Timed out", details: %{}}, :timeout},
      {Error.config_error("Bad config"), :config_error},
      {%Jido.Error.InternalError{message: "Internal", details: %{}}, :internal}
    ]

    for {error, type} <- errors do
      assert Error.to_map(error).type == type

      assert error.__struct__ in [
               Error.ValidationError,
               Error.ExecutionError,
               Error.TimeoutError,
               Error.InternalError
             ]
    end
  end

  @tag obligation: "jido.error.I3"
  test "projects the shared errors used by Signal boundaries" do
    errors = [
      {%Jido.Error.ValidationError{message: "Bad input", details: %{}}, :validation_error},
      {%Jido.Error.ExecutionError{message: "Failed", details: %{}}, :execution_error},
      {%Jido.Error.RoutingError{message: "No route", details: %{}}, :routing_error},
      {%Jido.Error.TimeoutError{message: "Timed out", details: %{}}, :timeout},
      {%Jido.Error.RoutingError{message: "Dispatch failed", details: %{}}, :routing_error},
      {%Jido.Error.InternalError{message: "Internal", details: %{}}, :internal}
    ]

    for {error, type} <- errors do
      assert Error.to_map(error).type == type
      assert String.starts_with?(inspect(error.__struct__), "Jido.Error.")
    end
  end

  @tag obligation: "jido.error.I3"
  test "projects Agent authoring errors by their shared meaning" do
    unmatched = %Jido.Error.ValidationError{code: :unmatched_input, message: "No route"}
    invalid = %Jido.Error.ValidationError{code: :invalid_state, message: "Invalid state"}

    assert Error.to_map(unmatched).type == :routing_error
    assert Error.to_map(invalid).type == :validation_error
  end

  @tag obligation: ["jido.error.I3", "jido.error.I4", "jido.error.I5"]
  test "classifies Layer 1 Joi, Expr, and Codec validation exceptions as non-retryable validation errors" do
    {:error, joi_issues} = Jido.Joi.parse(Jido.Joi.object(%{age: Jido.Joi.integer()}), %{age: "bad"})
    joi_error = %Jido.Joi.ParseError{errors: joi_issues}

    expr_error = %Jido.Expr.Error{
      reason: :division_by_zero,
      operator: :/,
      path: [:operands, 1],
      details: %{types: [:integer, :integer], password: "secret-value"}
    }

    document_error = %Jido.Codec.Document.Error{
      message: "codec document exceeds its nesting limit",
      reason: :depth,
      path: ["steps", 0],
      details: %{maximum_depth: 100}
    }

    value_error = %Jido.Codec.Value.Error{
      message: "codec data contains an unsupported value",
      reason: :value,
      path: [:payload, :items, 1],
      details: %{token: "secret-token"}
    }

    for error <- [joi_error, expr_error, document_error, value_error] do
      assert Error.type(error) == :validation_error
      refute Error.retryable?(error)
      projection = Error.to_map(error)
      assert projection.type == :validation_error
      refute projection.retryable?
      assert Map.keys(projection) |> Enum.sort() == [:details, :message, :retryable?, :type]
      encoded = Jason.encode!(projection)
      refute encoded =~ "secret-value"
      refute encoded =~ "secret-token"
    end

    joi_map = Error.to_map(joi_error)
    assert [%{code: :invalid_type, path: [:age], message: message}] = joi_map.details.errors
    assert is_binary(message)

    expr_map = Error.to_map(expr_error)
    assert expr_map.details.reason == :division_by_zero
    assert expr_map.details.operator == :/
    assert expr_map.details.path == [:operands, 1]
    assert expr_map.details.types == [:integer, :integer]
    assert expr_map.details.password == "[REDACTED]"

    doc_map = Error.to_map(document_error)
    assert doc_map.details == %{reason: :depth, path: ["steps", 0], maximum_depth: 100}

    val_map = Error.to_map(value_error)
    assert val_map.details == %{reason: :value, path: [:payload, :items, 1], token: "[REDACTED]"}
  end
end
