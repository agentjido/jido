defmodule Jido.Error.TransportTest do
  use Covenant.Case, component: "jido.error", async: true

  @moduletag obligation: ["jido.error.I4", "jido.error.I6"]
  alias Jido.Error

  defmodule ExternalError do
    defexception [:message, :details, :reason]
  end

  defmodule BadInspect do
    defstruct [:token]
  end

  defmodule InvalidMessageError do
    defexception []

    @impl true
    def message(_error), do: "invalid" <> <<255>>
  end

  defmodule MessageProbeError do
    defexception [:probe, message: "private-marker-9387"]

    @impl true
    def message(error) do
      send(error.probe, :message_rendered)
      error.message
    end
  end

  defmodule NonBinaryMessageError do
    defexception [:token]

    @impl true
    def message(error), do: error.token
  end

  defmodule ValidationAction do
    use Jido.Action,
      name: "error_transport_validation",
      schema:
        Jido.Joi.object(%{
          name: Jido.Joi.string(),
          users: Jido.Joi.list(Jido.Joi.object(%{name: Jido.Joi.string()}))
        })

    def run(params, _context), do: {:ok, params}
  end

  test "projects only explicit details from unrelated exceptions" do
    error = %ExternalError{
      message: "External error",
      details: %{reason: :public_reason},
      reason: :internal_reason
    }

    assert Error.to_map(error).details == %{reason: :public_reason}
  end

  test "bounds projected groups and the child messages they render" do
    errors = for i <- 1..25, do: Error.validation_error("child #{i}")
    group = Error.to_class(errors)

    assert %{details: %{errors: projected}, message: message} = Error.to_map(group)
    assert Enum.count(projected) == 20
    assert List.last(projected).message == "child 20"
    refute message =~ "child 21"

    assert %{details: %{errors: "[IMPROPER LIST]"}, message: fallback} =
             Error.to_map(%{group | errors: [hd(errors) | :malformed]})

    assert is_binary(fallback)
  end

  describe "transport key policy" do
    test "bounds long string keys after applying the full key policy" do
      for {suffix, expected} <- [
            {"field", "visible"},
            {"password", "[REDACTED]"},
            {"stacktrace", "[OMITTED]"}
          ],
          prefix <- [String.duplicate("x", 700), :binary.copy(<<255>>, 700)] do
        key = prefix <> suffix
        value = if suffix == "field", do: "visible", else: "long-key-secret-9387"

        for entries <- [%{key => value}, [{key, value}]] do
          result = Error.to_map(Error.execution_error("Failed", details: %{nested: entries}))
          assert [{public_key, ^expected}] = Map.to_list(result.details.nested)
          assert String.valid?(public_key)
          assert String.length(public_key) <= 512 + String.length("...(truncated)")
          refute Jason.encode!(result) =~ "long-key-secret-9387"
        end

        result = Error.to_map(Error.execution_error("Failed", details: %{nested: {key, value}}))
        assert is_binary(result.details.nested)
        refute Jason.encode!(result) =~ "long-key-secret-9387"
      end
    end

    test "unknown errors sanitize stored reasons before making a message" do
      error =
        Error.Internal.UnknownError.exception(
          error: %{
            password: "private-marker-9387",
            stacktrace: ["private-marker-9387"],
            visible: 42
          }
        )

      result = Error.to_map(error)
      refute Jason.encode!(result) =~ "private-marker-9387"
      assert result.message =~ "42"
      assert result.type == :internal
    end

    test "tuple and mixed-list details retain key redaction" do
      for key <- [:password, "accessToken", :stacktrace],
          nested <- [
            [{key, "private-marker-9387"}, :other],
            {%{key => "private-marker-9387"}, :other}
          ] do
        result = Error.to_map(Error.execution_error("Failed", details: %{nested: nested}))
        refute Jason.encode!(result) =~ "private-marker-9387"
        assert Jason.encode!(result) =~ "other"
      end
    end

    test "improper nested lists have a bounded JSON-safe fallback without leaking details" do
      for value <- [
            [{:ok, 1} | :bad],
            [1 | :bad],
            [{:password, "hidden"} | %{token: "hidden"}],
            Enum.reduce(1..100, :bad, fn _, tail -> [{:password, "hidden"} | tail] end)
          ] do
        result = Error.to_map(Error.validation_error("Invalid", details: %{nested: value}))
        assert result.details.nested == "[IMPROPER LIST]"
        refute Jason.encode!(result) =~ "hidden"

        result = Error.to_map(%{type: :validation_error, message: "Invalid", details: value})
        assert result.details == %{value: "[IMPROPER LIST]"}
        refute result.retryable?
        refute Jason.encode!(result) =~ "hidden"
      end

      result =
        Error.to_map(
          Error.validation_error("Invalid",
            details: %{nested: [password: "hidden", visible: [1, 2]]}
          )
        )

      assert result.details.nested == %{password: "[REDACTED]", visible: [1, 2]}
    end

    test "list classification checks beyond the output limit and keeps empty lists" do
      pairs = List.duplicate({:visible, 1}, 20)
      improper = [1 | %{token: "hidden"}]

      result =
        Error.to_map(%{
          message: "Invalid",
          details: %{
            empty: [],
            pairs: pairs,
            mixed: pairs ++ [2],
            nested: [improper]
          }
        })

      assert result.details.empty == []
      assert result.details.pairs == %{visible: 1}
      assert result.details.mixed == List.duplicate("{:visible, 1}", 20)
      assert result.details.nested == ["[IMPROPER LIST]"]
      refute Jason.encode!(result) =~ "hidden"
    end

    test "normalizes absent, scalar and opaque details for JSON transport" do
      for details <- [nil, []] do
        assert Error.to_map(%{message: "failed", details: details}).details == %{}
      end

      assert Error.to_map(%{message: "failed", details: 42}).details == %{value: 42}
      reference = make_ref()

      result =
        Error.to_map(%{message: "failed", details: %{reference: reference, bits: <<1::1>>}})

      assert result.details.reference == inspect(reference)
      assert result.details.bits == "<<1::size(1)>>"
      assert Jason.encode!(result)

      assert Error.to_map(%{message: %{message: 42}}).message == "42"

      assert Error.to_map(%{type: "validation_error", message: "invalid"}).type ==
               :validation_error

      assert Error.to_map(%{"type" => :timeout, "message" => "late"}).type == :timeout

      assert Error.execution_error("failed", details: :invalid, attempt: 3).details == %{
               attempt: 3
             }
    end

    test "retry hints survive transport wrappers and take priority over type defaults" do
      for key <- [:retry, :retryable, :retryable?], hint <- [true, false] do
        error = %{type: :validation_error, details: [{key, hint}]}
        assert Error.retryable?(error) == hint
        assert Error.retryable?({:error, error, [:already_completed]}) == hint
        assert Error.retryable?(%{details: %{details: %{key => hint}}}) == hint
      end

      for hint <- [true, false], key <- [:retryable, "retryable", "retryable?"] do
        assert Error.retryable?(%{key => hint}) == hint
      end

      refute Error.retryable?(%{type: "validation_error"})
      refute Error.retryable?(%{"type" => :config_error})
      refute Error.retryable?(%{"details" => %{"retry" => false}})
      assert Error.retryable?(%{details: %{details: %{unknown: true}}})
      assert Error.retryable?(%{details: [unknown: true]})
      assert Error.retryable?(%{details: [:unknown]})

      for key <- [:details, "details", :reason, "reason"] do
        within_limit =
          Enum.reduce(1..3, %{retryable?: false}, fn _, nested -> %{key => nested} end)

        outside_limit =
          Enum.reduce(1..4, %{retryable?: false}, fn _, nested -> %{key => nested} end)

        refute Error.retryable?(within_limit)
        assert Error.retryable?(outside_limit)
      end
    end

    test "redacts sensitive keys in maps and key-value lists without changing key names" do
      keys = [
        :api_key,
        "API.KEY",
        "prefixApiKeySuffix",
        :authorization,
        "AUTHORIZATION-header",
        :cookie,
        "Set-Cookie",
        :credential,
        "userCredentials",
        :passphrase,
        "key-passphrase",
        :password,
        "pass / word",
        :private_key,
        "PRIVATE-KEY",
        :secret,
        "clientSecretValue",
        :signature,
        "X-Webhook-Signature",
        :token,
        "accessToken",
        "to\tken",
        "seécret"
      ]

      for key <- keys, entries <- [%{key => "hidden"}, [{key, "hidden"}]] do
        assert Error.sensitive_key?(key)
        error = Error.execution_error("Failed", details: %{nested: entries})
        result = Error.to_map(error)

        assert result.details.nested == %{key => "[REDACTED]"}
        refute Jason.encode!(result) =~ "hidden"
      end

      refute Error.sensitive_key?(:name)
      refute Error.sensitive_key?("status")
      refute Error.sensitive_key?(123)
      refute Error.sensitive_key?({:password, 1})
    end

    test "redaction takes priority over stacktrace omission" do
      for key <- [:token_stacktrace, "STACK.TRACE-password", "secretStackTrace"],
          entries <- [%{key => <<255>>}, [{key, <<255>>}]] do
        error = Error.execution_error("Failed", details: %{nested: entries})
        assert Error.to_map(error).details.nested == %{key => "[REDACTED]"}
      end
    end

    test "keeps key handling for invalid binaries and non-string map keys" do
      details = %{
        <<255>> => "visible",
        (<<255>> <> "TOKEN") => "hidden",
        {:password, 1} => "hidden",
        123 => "visible"
      }

      error = Error.execution_error("Failed", details: %{nested: details})

      assert Error.to_map(error).details.nested == %{
               "�" => "visible",
               "�TOKEN" => "[REDACTED]",
               "[COMPLEX_KEY]" => "hidden",
               "123" => "visible"
             }

      pair_list = Error.execution_error("Failed", details: %{nested: [{123, "visible"}]})
      assert Error.to_map(pair_list).details.nested == %{"123" => "visible"}
      assert Jason.encode!(Error.to_map(error))
    end

    test "omits stacktrace variants and keeps ordinary keys visible" do
      for key <- [
            :stacktrace,
            :stack_trace,
            "StackTrace",
            "call-stack.trace-value",
            "sta ck/trace"
          ] do
        for entries <- [%{key => "hidden"}, [{key, "hidden"}]] do
          error = Error.execution_error("Failed", details: %{nested: entries})
          assert Error.to_map(error).details.nested == %{key => "[OMITTED]"}
        end
      end

      details = %{"api" => 1, "key" => 2, "stack" => 3, "trace" => 4, name: "visible"}
      error = Error.execution_error("Failed", details: %{nested: details})
      assert Error.to_map(error).details.nested == details
    end
  end

  describe "transport boundaries" do
    test "preserves field names and indexes in validation paths" do
      for path <- [[:name], ["name"], [:users, 0, :name], ["users", 19, "name"]] do
        details = %{errors: [%{code: :required, message: "is required", path: path}]}

        for error <- [
              Error.validation_error("Invalid", details: details),
              Jido.Error.validation_error("Invalid", details)
            ] do
          assert Error.to_map(error).details.errors == details.errors
        end
      end
    end

    test "preserves real Joi validation paths through execution and JSON transport" do
      for {params, path} <- [
            {%{users: []}, [:name]},
            {%{name: "example", users: [%{name: 123}]}, [:users, 0, :name]}
          ] do
        assert {:error, %Jido.Error.ValidationError{} = error} =
                 Jido.Exec.run(ValidationAction, params)

        assert [%{path: ^path}] = error.details.errors
        result = Error.to_map(error)
        assert result.details.errors == Jido.Error.to_map(error).details.errors

        encoded_path =
          Enum.map(path, fn part -> if is_atom(part), do: to_string(part), else: part end)

        decoded = result |> Jason.encode!() |> Jason.decode!()
        assert [%{"path" => ^encoded_path}] = decoded["details"]["errors"]
      end
    end

    test "preserves scalar leaves at the container depth limit" do
      values = [nil, true, false, :field, 42, 1.5, "field"]
      error = Error.execution_error("Failed", details: %{a: %{b: %{c: values}}})

      assert Error.to_map(error).details.a.b.c == values
    end

    test "keeps invalid binary leaves safe for JSON transport" do
      error = Error.execution_error("Failed", details: %{a: %{b: %{c: [<<255>>]}}})
      result = Error.to_map(error)

      assert result.details.a.b.c == ["<<255>>"]
      assert Jason.encode!(result)
    end

    test "sanitizes invalid UTF-8 in direct, nested, and exception messages" do
      for error <- [
            %{message: "direct" <> <<255>>},
            %{message: %{message: "nested" <> <<255>>}},
            %InvalidMessageError{}
          ] do
        result = Error.to_map(error)

        assert String.valid?(result.message)
        assert Jason.encode!(result)
      end

      result =
        Error.to_map(
          Error.execution_error("outer",
            details: %{
              <<255>> => "invalid key",
              message: "nested" <> <<255>>,
              exception: %InvalidMessageError{}
            }
          )
        )

      assert String.valid?(result.details.message)

      assert result.details.exception.type ==
               "Jido.Error.TransportTest.InvalidMessageError"

      assert String.valid?(result.details.exception.message)

      assert Enum.all?(Map.keys(result.details), fn key ->
               not is_binary(key) or String.valid?(key)
             end)

      assert Jason.encode!(result)
    end

    test "contains exception message and inspection failures" do
      for message_failure <- [:raise, :throw, :exit],
          inspect_failure <- [:raise, :throw, :exit] do
        error = %Jido.Test.Error.Transport.UnrenderableError{
          message_failure: message_failure,
          inspect_failure: inspect_failure
        }

        result = Error.to_map(error)

        assert result.message == "[EXCEPTION MESSAGE UNAVAILABLE]"
        assert String.valid?(result.message)
        assert Map.keys(result) |> Enum.sort() == [:details, :message, :retryable?, :type]
        assert Jason.encode!(result)

        key_projection =
          Error.to_map(Error.execution_error("Failed", details: %{nested: %{error => "visible"}}))

        assert key_projection.details.nested == %{"#Inspect.Error" => "visible"}
      end
    end

    test "uses a safe fallback for nested messages and redacts non-exception group entries" do
      error = %NonBinaryMessageError{token: {:private, "sample-token"}}
      outer = Error.execution_error("Failed", details: %{cause: error})
      group = %Error.Invalid{errors: [%{token: "sample-token"}]}

      assert Error.to_map(error).message == "[EXCEPTION MESSAGE UNAVAILABLE]"
      assert Error.to_map(outer).details.cause.message == "[EXCEPTION MESSAGE UNAVAILABLE]"
      assert Error.to_map(group).message =~ "[REDACTED]"
      refute Error.to_map(group).message =~ "sample-token"
    end

    test "bounds nested public messages before rendering them" do
      for key <- [:message, "message"] do
        within_limit = Enum.reduce(1..4, "visible", fn _, message -> %{key => message} end)
        outside_limit = Enum.reduce(1..5, "hidden", fn _, message -> %{key => message} end)

        non_message =
          Enum.reduce(1..4, %{visible: 42}, fn _, message -> %{key => message} end)

        assert Error.to_map(%{message: within_limit}).message == "visible"
        assert Error.to_map(%{message: outside_limit}).message == "[DEPTH_LIMIT]"
        assert Error.to_map(%{message: non_message}).message =~ "visible"
      end
    end

    test "canonicalizes known and unknown atom and string error types" do
      for type <- [:timeout, "timeout", " :timeout "] do
        assert Error.to_map(%{type: type, message: "late"}).type == :timeout
      end

      for type <- [:unknown_error, "unknown_error", " UNKNOWN_ERROR "] do
        assert Error.to_map(%{type: type, message: "unknown"}).type == :internal
      end
    end

    test "bounds long invalid binaries and redacts them under sensitive keys" do
      for value <- [
            :binary.copy(<<255>>, 2048),
            String.duplicate("x", 700) <> <<255>>,
            <<255>> <> String.duplicate("x", 700)
          ] do
        leaf = %{value: value, password: value}
        error = Error.execution_error("Failed", details: %{a: %{b: %{c: leaf}}})
        result = Error.to_map(error)

        assert result.details.a.b.c.password == "[REDACTED]"
        assert String.valid?(result.details.a.b.c.value)
        assert String.length(result.details.a.b.c.value) <= 512 + String.length("...(truncated)")
        assert Jason.encode!(result)
      end
    end

    test "uses exact text truncation boundaries and keeps the first character" do
      exact = "a" <> String.duplicate("x", 511)
      over = exact <> "y"

      exact_result = Error.to_map(%{message: exact, details: %{value: exact}})
      over_result = Error.to_map(%{message: over, details: %{value: over}})

      assert exact_result.message == exact
      assert exact_result.details.value == exact
      assert over_result.message == exact <> "...(truncated)"
      assert over_result.details.value == exact <> "...(truncated)"
    end

    test "still stops containers and opaque terms at the depth limit" do
      values = [%{value: "hidden"}, ["hidden"], %BadInspect{token: "hidden"}, {:value, "hidden"}]
      error = Error.execution_error("Failed", details: %{a: %{b: %{c: values}}})

      assert Error.to_map(error).details.a.b.c == List.duplicate("[DEPTH_LIMIT]", 4)
    end

    test "tuple traversal consumes one depth level" do
      error =
        Error.execution_error("Failed",
          details: %{a: %{b: %{c: {:tag, :value, %{hidden: true}}}}}
        )

      assert Error.to_map(error).details.a.b.c ==
               inspect({:tag, :value, "[DEPTH_LIMIT]"})
    end

    test "still redacts and truncates values at the depth limit" do
      leaf = %{
        password: "hidden-password",
        accessToken: "hidden-token",
        stackTrace: [{__MODULE__, :test, 0, []}],
        text: String.duplicate("x", 700),
        nested: %{value: "hidden"}
      }

      error = Error.execution_error("Failed", details: %{a: [%{b: leaf}]})
      result = Error.to_map(error)

      assert result.details.a == [
               %{
                 b: %{
                   password: "[REDACTED]",
                   accessToken: "[REDACTED]",
                   stackTrace: "[OMITTED]",
                   text: String.duplicate("x", 512) <> "...(truncated)",
                   nested: "[DEPTH_LIMIT]"
                 }
               }
             ]

      refute Jason.encode!(result) =~ "hidden"
    end

    test "still bounds validation error counts and path lengths" do
      errors = List.duplicate(%{path: Enum.to_list(0..24)}, 25)
      error = Error.validation_error("Invalid", details: %{errors: errors})
      result = Error.to_map(error)

      assert result.details.errors == List.duplicate(%{path: Enum.to_list(0..19)}, 20)
    end

    test "bounds and contains malformed Joi.ParseError payloads" do
      malformed = %Jido.Joi.ParseError{errors: [%{code: :bad, path: [:a], message: "m"} | :tail]}
      result = Error.to_map(malformed)

      assert result.type == :validation_error
      refute result.retryable?
      assert result.message == "[EXCEPTION MESSAGE UNAVAILABLE]"
      assert result.details == %{errors: "[IMPROPER LIST]"}
      assert Jason.encode!(result)
    end
  end
end
