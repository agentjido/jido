defmodule Jido.Statechart.BasicHTTPTest do
  # The loopback round trips use the real one-second HTTP deadline.
  use ExUnit.Case, async: false

  alias Jido.Signal
  alias Jido.Statechart.BasicHTTP
  alias Jido.Statechart.Conformance.HTTPListener

  @form "application/x-www-form-urlencoded"

  test "type/0 returns the W3C Basic HTTP Event I/O processor URI" do
    assert BasicHTTP.type() == "http://www.w3.org/TR/scxml/#BasicHTTPEventProcessor"
  end

  describe "receive_post/3" do
    test "a form body names the event and decodes JSON values" do
      body = "_scxmleventname=order.paid&amount=42&tags=%5B%22a%22%5D&note=plain&note=text"

      assert :ok = BasicHTTP.receive_post(self(), body, "Application/X-WWW-Form-Urlencoded; charset=utf-8")

      signal = received_signal()
      assert signal.type == "order.paid"
      assert signal.source == "/statechart/http"
      assert signal.data == %{"amount" => 42, "tags" => ["a"], "note" => ["plain", "text"]}
      assert Signal.get_context(signal, "scxmlhttpmethod") == "POST"
      assert Signal.get_context(signal, "scxmlhttpname") == "order.paid"
    end

    test "a form body without an event name becomes a POST event" do
      assert :ok = BasicHTTP.receive_post(self(), "", @form)

      signal = received_signal()
      assert signal.type == "POST"
      assert signal.data == %{}
      assert Signal.get_context(signal, "scxmlhttpmethod") == "POST"
      assert Signal.get_context(signal, "scxmlhttpname") == nil
    end

    test "the default content type is a form" do
      assert :ok = BasicHTTP.receive_post(self(), "_scxmleventname=ping")
      assert %Signal{type: "ping", data: %{}} = received_signal()
    end

    test "another content type keeps the raw body under the POST event" do
      assert :ok = BasicHTTP.receive_post(self(), ~s({"a":1}), "application/json")

      signal = received_signal()
      assert signal.type == "POST"
      assert signal.data == %{body: ~s({"a":1})}
      assert Signal.get_context(signal, "scxmlhttpname") == nil
    end

    test "an invalid event name returns the Signal error without sending" do
      assert BasicHTTP.receive_post(self(), "_scxmleventname=", @form) ==
               {:error, "parse error: too small: must have at least 1 character(s), at type"}

      refute_received {:"$gen_cast", _event}
    end

    test "whitespace before a media type parameter does not bypass form validation" do
      type = "Application/X-WWW-Form-Urlencoded ; charset=UTF-8"
      assert {:error, :invalid_form} = BasicHTTP.receive_post(self(), "key=%zz", type)
      assert {:error, :invalid_form} = BasicHTTP.receive_post(self(), "a=%FF", type)
      refute_received {:"$gen_cast", _event}

      assert :ok = BasicHTTP.receive_post(self(), "rate=50%25", type)
      assert %Signal{type: "POST", data: %{"rate" => "50%"}} = received_signal()
    end

    test "a malformed percent escape returns invalid_form without sending" do
      for body <- ["key=%zz", "key=%4", "key=50%", "key=%%41", "%zz=1", "_scxmleventname=%zz", "a=1&b=%G1"] do
        assert {body, BasicHTTP.receive_post(self(), body, @form)} == {body, {:error, :invalid_form}}
      end

      refute_received {:"$gen_cast", _event}
    end

    test "a form that does not decode to UTF-8 returns invalid_form without sending" do
      for body <- ["a=%FF", "%FF=1", "_scxmleventname=%FF", "a=%C3&b=%A9", <<"a=", 0xFF>>] do
        assert {body, BasicHTTP.receive_post(self(), body, @form)} == {body, {:error, :invalid_form}}
      end

      refute_received {:"$gen_cast", _event}
    end

    test "escaped percent signs and multibyte UTF-8 are valid form data" do
      body = "rate=50%25&literal=%2541&name=Zo%C3%AB+%e2%82%ac&raw=é"

      assert :ok = BasicHTTP.receive_post(self(), body, @form)

      assert received_signal().data == %{
               "rate" => "50%",
               "literal" => "%41",
               "name" => "Zoë €",
               "raw" => "é"
             }
    end

    test "another content type is not checked as a form" do
      assert :ok = BasicHTTP.receive_post(self(), "100%", "text/plain")
      assert %Signal{type: "POST", data: %{body: "100%"}} = received_signal()
    end
  end

  describe "post/2" do
    setup do
      {:ok, listener} = HTTPListener.start(self())
      on_exit(fn -> :inets.stop(:httpd, listener) end)
      %{url: "http://127.0.0.1:#{:httpd.info(listener, [:port])[:port]}"}
    end

    test "form posts round trip through receive_post", %{url: url} do
      data = %{
        "count" => 3,
        "flag" => true,
        "json_text" => "[1]",
        "label" => "plain text",
        "_scxmleventname" => "ignored"
      }

      assert :ok = BasicHTTP.post(url <> "/", %{name: "order.shipped", data: data})

      signal = received_signal()
      assert signal.type == "order.shipped"

      assert signal.data == %{
               "count" => 3,
               "flag" => true,
               "json_text" => "[1]",
               "label" => "plain text"
             }

      assert Signal.get_context(signal, "scxmlhttpname") == "order.shipped"
    end

    test "a post without an event name uses the data's event name field", %{url: url} do
      assert :ok = BasicHTTP.post(url <> "/", %{name: nil, data: %{"_scxmleventname" => "named"}})
      assert %Signal{type: "named", data: %{}} = received_signal()
    end

    test "a post without data sends only the event name", %{url: url} do
      assert :ok = BasicHTTP.post(url <> "/", %{name: "order.closed", data: nil})
      assert %Signal{type: "order.closed", data: data} = received_signal()
      assert data == %{}
    end

    test "a binary body is sent as text/plain", %{url: url} do
      assert :ok = BasicHTTP.post(url <> "/", %{name: "ignored", data: "raw body"})

      signal = received_signal()
      assert signal.type == "POST"
      assert signal.data == %{body: "raw body"}
    end

    test "a non-success status returns http_status", %{url: url} do
      assert BasicHTTP.post(url <> "/missing", %{name: "test", data: %{}}) ==
               {:error, {:http_status, 405}}

      refute_received {:"$gen_cast", _event}
    end
  end

  test "post/2 returns the transport error when nothing listens" do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :ok = :gen_tcp.close(socket)

    assert {:error, %Req.TransportError{reason: :econnrefused}} =
             BasicHTTP.post("http://127.0.0.1:#{port}/", %{name: "test", data: %{}})
  end

  defp received_signal do
    assert_receive {:"$gen_cast", {:turn, _id, %Signal{} = signal, _context, :infinity, nil}}
    signal
  end
end
