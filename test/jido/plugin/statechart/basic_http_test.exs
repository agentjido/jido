defmodule Jido.Statechart.BasicHTTPTest do
  use ExUnit.Case, async: true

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

      assert BasicHTTP.receive_post(self(), "_scxmleventname=%FF", @form) ==
               {:error, "parse error: must be valid UTF-8, at type"}

      refute_received {:"$gen_cast", _event}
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
