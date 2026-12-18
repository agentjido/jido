defmodule Jido.Signal.PublicBoundaryErrorsTest do
  use Covenant.Case, component: "jido.signal", async: true

  import Jido.Test.InvalidCall

  @moduletag obligation: "jido.signal.I4"

  alias Jido.Signal
  alias Jido.Signal.Context
  alias Jido.Signal.Router
  alias Jido.Signal.Router.Route
  alias Jido.Trace

  describe "Signal error boundaries" do
    @tag obligation: "jido.signal.I4"
    test "names only the extension value kinds the check accepts" do
      for value <- [URI.parse("https://example.com"), DateTime.utc_now(), 1.5] do
        assert {:error, message} = Signal.new(%{type: "event", source: "/test", myext: value})
        assert message =~ "Boolean, signed 32-bit Integer, String, or Binary; got:"
      end
    end

    test "returns validation errors for struct attribute maps" do
      for attrs <- [%URI{}, MapSet.new([:item])] do
        for result <- [
              Signal.new(attrs),
              Signal.new("event", %{}, attrs),
              Jido.Signal.Codec.from_map(attrs),
              Signal.new(type: "event", source: "/test", extensions: attrs),
              Context.normalize(attrs),
              Jido.Test.Signal.Fixtures.Signals.UserCreated.new(%{}, attrs),
              Jido.Signal.Codec.deserialize(:erlang.term_to_binary(attrs), format: :erlang_term)
            ] do
          assert {:error, _reason} = result
        end
      end

      data = %URI{path: "/domain"}
      assert {:ok, signal} = Signal.new("event", data, source: "/test", tenantid: "one")
      assert signal.data == data
      assert signal.extensions == %{"tenantid" => "one"}
    end

    test "reject invalid constructor and definition inputs" do
      invalid = Process.get({__MODULE__, :invalid_definition}, :invalid)

      assert {:error, "expected Signal options to be a map or keyword list"} =
               Signal.__normalize_definition_attrs__(invalid, %{})

      assert {:error, "parse error: expected a map or keyword list"} = Signal.new(invalid)

      assert {:error, message} = Signal.new(:invalid, %{}, [])
      assert message =~ "expected new/3"

      assert_raise ArgumentError, ~r/invalid signal: parse error: expected a map or keyword list/, fn ->
        Signal.new!(invalid)
      end

      assert_raise ArgumentError, ~r/invalid signal: expected new\/3/, fn ->
        Signal.new!(invalid, %{}, [])
      end
    end

    test "raises at the serialization convenience boundary" do
      assert_raise RuntimeError, ~r/serialization failed/, fn ->
        Jido.Signal.Codec.serialize!(:invalid)
      end
    end
  end

  describe "Context error boundaries" do
    test "returns stable fallback values for invalid Signal inputs" do
      assert {:error, "expected a Signal struct"} = Context.put(:invalid, "tenantid", "one")
      assert Context.get(:invalid, "tenantid") == nil
      assert Context.delete(:invalid, "tenantid") == :invalid
      assert Context.names(:invalid) == []
    end

    test "rejects invalid extension names and values" do
      assert {:error, "invalid extension name 42"} = Context.normalize_name(42)

      assert {:error, message} = Context.normalize(%{"tenantid" => 2_147_483_648})
      assert message =~ "extension values"
    end
  end

  describe "Router error boundaries" do
    test "rejects predicates with improper argument lists on admission" do
      predicate = {__MODULE__, :match, [:arg | :tail]}
      route = %Route{path: "valid.path", target: :target, match: predicate}

      assert {:error, _error} = Router.new(route)
      assert {:error, _error} = Router.new({"valid.path", predicate, :target})
    end

    test "rejects improper route and path collections before traversal" do
      router = Router.new!({"valid.path", :target})
      route = %Route{path: "valid.path", target: :target}
      invalid = [{"valid.path", :target} | :tail]

      for result <- [
            Router.normalize(invalid),
            Router.new(invalid),
            Router.add(router, invalid),
            Router.merge(router, invalid),
            Router.validate([route | :tail]),
            Router.remove(router, ["valid.path" | :tail])
          ] do
        assert {:error, _} = result
      end

      signal = Signal.new!("valid.path", %{}, source: "/test")
      assert Router.filter([signal | :tail], "**") == []
      assert {:ok, [:target]} = Router.route(router, signal)
    end

    test "rejects invalid route definitions through each public constructor" do
      assert {:error, %Jido.Error.ValidationError{}} = Router.normalize(:invalid)
      assert_raise Jido.Error.ValidationError, fn -> Router.new!(:invalid) end

      assert {:ok, router} = Router.new()
      assert {:ok, _router} = Router.new(nil, [])

      assert {:error, %Jido.Error.ValidationError{details: %{field: "opts", value: [unknown: true]}}} =
               Router.new(nil, unknown: true)

      assert {:error, %Jido.Error.ValidationError{details: %{field: "opts", value: :invalid}}} =
               Router.new({"valid.path", :target}, :invalid)

      assert_rejected(Jido.Error.ValidationError, {Router, :new!, [{"valid.path", :target}, [unknown: true]]})

      assert {:error, %Jido.Error.ValidationError{details: %{value: :invalid}}} =
               Router.merge(router, :invalid)

      assert {:error, %Jido.Error.ValidationError{}} = Router.validate(:invalid)
      assert {:error, %Jido.Error.ValidationError{}} = Router.validate([:invalid])
    end

    test "returns stable routing errors for invalid Signal types" do
      assert {:ok, router} = Router.new()

      nil_type = %Signal{id: "one", source: "/test", type: nil}
      assert {:error, error} = Router.route(router, nil_type)
      assert error.details.reason == :nil_signal_type

      invalid_type = %Signal{id: "two", source: "/test", type: :invalid}
      assert {:error, error} = Router.route(router, invalid_type)
      assert error.details.reason == :invalid_signal_type
    end

    test "uses safe fallbacks for invalid patterns and values" do
      assert Router.filter([], "invalid..path") == []
      assert Router.filter(:invalid, "valid.path") == []
      refute Router.matches?(:invalid, "valid.path")
      refute Router.has_route?(:invalid, "valid.path")
    end

    test "returns a validation error for an invalid Route struct" do
      assert {:error, %Jido.Error.ValidationError{}} =
               Router.normalize(%Route{path: "invalid..path", target: :target})
    end
  end

  describe "Boundary sensitive key redaction" do
    test "redacts sensitive key fragments aligned with Jido.Error across both profiles" do
      sensitive_keys = [
        :user_password,
        :db_secret,
        :auth_token,
        :bearer_authorization,
        :github_api_key,
        "apiKey",
        :oauth_credentials,
        :ssh_private_key,
        "privateKey",
        :query_params,
        :session_cookie,
        :wallet_passphrase,
        :hmac_signature
      ]

      for profile <- [:telemetry, :transport], key <- sensitive_keys do
        sanitized = Jido.Signal.Boundary.sanitize(%{key => "secret-value", safe_field: "visible"}, profile)
        lookup = if profile == :transport and is_atom(key), do: Atom.to_string(key), else: key
        safe_key = if profile == :transport, do: "safe_field", else: :safe_field

        assert sanitized[lookup] == "[REDACTED]"
        assert sanitized[safe_key] == "visible"
      end

      assert {:docs_v1, _, _, _, %{"en" => doc}, _, _} = Code.fetch_docs(Jido.Signal.Boundary)
      assert doc =~ "Sanitizes and previews"
    end
  end

  describe "Trace error boundaries" do
    test "exposes its schema and rejects invalid values" do
      assert Jido.Joi.Schema.kind(Trace.schema()) == :struct
      refute Trace.valid?(:invalid)
      assert Context.get_trace(:invalid) == nil
      assert {:error, :invalid_traceparent} = Trace.from_traceparent(:invalid)
      assert {:error, :invalid_args} = Context.put_trace(:invalid, :invalid)
    end

    test "raises when formatting or deriving from an invalid Trace" do
      invalid = %Trace{
        trace_id: String.duplicate("0", 32),
        span_id: String.duplicate("0", 16),
        trace_flags: "00"
      }

      assert_raise ArgumentError, "invalid parent Trace", fn -> Trace.child(invalid) end
      assert_raise ArgumentError, "invalid Trace", fn -> Trace.to_traceparent(invalid) end
    end
  end
end
