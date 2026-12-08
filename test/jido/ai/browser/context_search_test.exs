defmodule Jido.AI.Browser.ContextSearchTest do
  use Covenant.Case, component: "jido.ai.tools", async: false

  import Mimic

  alias Jido.AI.Agent.Plugin
  alias Jido.AI.Browser.{Address, Search, Transport}

  @moduletag obligation: "jido.ai.tools.I7"
  @ip {93, 184, 216, 34}
  @source "https://hexdocs.pm/jido/guide/start.html"

  defmodule ResearchAgent do
    use Jido.AI.Agent, name: "context_browser_research"

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        instructions "Search, read a permitted result, and cite its URL."
      end

      tools do
        browser do
          allow("hexdocs.pm", path_prefix: "/jido/")
          expose([:search, :fetch])
        end
      end
    end
  end

  setup :set_mimic_global
  setup :verify_on_exit!

  setup do
    previous = Application.fetch_env(:jido, :browser)

    Application.put_env(:jido, :browser,
      allow: [%{"host" => "hexdocs.pm", "path_prefix" => "/jido/guide/"}],
      search: :context_dev,
      context_dev_api_key: "context-fixture-key"
    )

    on_exit(fn ->
      case previous do
        {:ok, config} -> Application.put_env(:jido, :browser, config)
        :error -> Application.delete_env(:jido, :browser)
      end
    end)

    context = %{
      plugin_inputs: %{
        Plugin => %Jido.Plugin.Input{
          prepared: %{
            browser: %{
              "allow" => [%{"host" => "hexdocs.pm", "path_prefix" => "/jido/"}],
              "expose" => ["search"]
            }
          }
        }
      }
    }

    %{context: context}
  end

  test "Context searches through the browser Action with Highlights and both allowlists", %{context: context} do
    expect(Address, :resolve, fn "api.context.dev" -> {:ok, @ip} end)

    expect(Transport, :post, fn uri, @ip, headers, body, deadline, 524_288 ->
      assert URI.to_string(uri) == "https://api.context.dev/v1/web/search"
      assert {"authorization", "Bearer context-fixture-key"} in headers
      assert {"content-type", "application/json"} in headers
      assert (deadline - System.monotonic_time(:millisecond)) in 1..8_000

      assert %{
               "query" => "Jido & Agents",
               "numResults" => 10,
               "highlightsOptions" => %{"enabled" => true, "maxCharacters" => 350}
             } = Jason.decode!(body)

      results = [
        %{url: "https://example.org/", title: "Outside"},
        %{url: "https://hexdocs.pm/jido/other.html", title: "Outside host scope"},
        %{url: "http://127.0.0.1/", title: "Local"},
        %{
          url: @source <> "#anchor",
          title: " Jido  guide ",
          description: "Fallback description.",
          highlights: %{code: "SUCCESS", highlights: [" First passage. ", "Second passage."]}
        },
        %{url: @source, title: "Duplicate"},
        %{url: @source, title: false}
      ]

      {:ok, %{status: 200, headers: [], body: Jason.encode!(%{results: results})}}
    end)

    assert {:ok, %{results: [%{url: @source, title: "Jido guide", snippet: "First passage. Second passage."}]}} =
             Search.run(%{query: "Jido & Agents"}, context)
  end

  test "missing, empty, and non-string Context keys stop before transport", %{context: context} do
    reject(&Address.resolve/1)

    for key <- [nil, "", false] do
      config = Application.fetch_env!(:jido, :browser)
      Application.put_env(:jido, :browser, Keyword.put(config, :context_dev_api_key, key))
      assert {:error, :search_not_configured} = Search.run(%{query: "Jido"}, context)
    end
  end

  test "invalid queries stop before Context transport", %{context: context} do
    reject(&Address.resolve/1)

    for query <- ["", "  ", String.duplicate("x", 513), false] do
      assert {:error, :invalid_query} = Search.run(%{query: query}, context)
    end
  end

  test "empty results are valid and unsuccessful or empty Highlights use descriptions", %{context: context} do
    stub(Address, :resolve, fn "api.context.dev" -> {:ok, @ip} end)

    for highlights <- [
          nil,
          %{code: "ERROR", highlights: ["Do not use"]},
          %{code: "SUCCESS", highlights: []},
          %{code: "SUCCESS", highlights: [" ", nil, false]}
        ] do
      expect(Transport, :post, fn _uri, @ip, _headers, _body, _deadline, _limit ->
        result = %{url: @source, title: "Jido", description: "Description.", highlights: highlights}
        {:ok, %{status: 200, headers: [], body: Jason.encode!(%{results: [result]})}}
      end)

      assert {:ok, %{results: [%{snippet: "Description."}]}} = Search.run(%{query: "Jido"}, context)
    end

    expect(Transport, :post, fn _uri, @ip, _headers, _body, _deadline, _limit ->
      {:ok, %{status: 200, headers: [], body: Jason.encode!(%{results: []})}}
    end)

    assert {:ok, %{results: []}} = Search.run(%{query: "Jido"}, context)
  end

  test "Context failures and invalid envelopes do not become empty success or reflect error payloads", %{
    context: context
  } do
    stub(Address, :resolve, fn "api.context.dev" -> {:ok, @ip} end)

    for response <- [
          {:ok, %{status: 301, headers: [{"location", "https://example.org/"}], body: "context-fixture-key"}},
          {:ok, %{status: 401, headers: [], body: "context-fixture-key"}},
          {:ok, %{status: 402, headers: [], body: "context-fixture-key"}},
          {:ok, %{status: 429, headers: [], body: "context-fixture-key"}},
          {:ok, %{status: 500, headers: [], body: "context-fixture-key"}},
          {:ok, %{status: 200, headers: [], body: "not JSON"}},
          {:ok, %{status: 200, headers: [], body: "{}"}},
          {:ok, %{status: 200, headers: [], body: "{\"results\":false}"}},
          {:ok, %{status: 200, headers: [{"content-encoding", "gzip"}], body: "{\"results\":[]}"}},
          {:error, "context-fixture-key"}
        ] do
      expect(Transport, :post, fn _uri, @ip, _headers, _body, _deadline, _limit -> response end)
      assert {:error, :search_failed} = Search.run(%{query: "Jido"}, context)
    end
  end

  test "Context result count and UTF-8 snippets keep the existing browser bounds", %{context: context} do
    expect(Address, :resolve, fn "api.context.dev" -> {:ok, @ip} end)

    expect(Transport, :post, fn _uri, @ip, _headers, _body, _deadline, _limit ->
      results =
        for i <- 1..10 do
          %{
            url: "https://hexdocs.pm/jido/guide/#{i}.html",
            title: String.duplicate("é", 200),
            description: "Fallback",
            highlights: %{code: "SUCCESS", highlights: [String.duplicate("é", 300)]}
          }
        end

      {:ok, %{status: 200, headers: [], body: Jason.encode!(%{results: results})}}
    end)

    assert {:ok, %{results: results}} = Search.run(%{query: "Jido"}, context)
    assert length(results) == 5
    assert Enum.all?(results, &(byte_size(&1.title) <= 160 and String.valid?(&1.title)))
    assert Enum.all?(results, &(byte_size(&1.snippet) <= 350 and String.valid?(&1.snippet)))
  end

  test "ReAct uses Context search, fetches a permitted source without its key, and cites it" do
    stub(Address, :resolve, fn _host -> {:ok, @ip} end)

    expect(Transport, :post, fn %{host: "api.context.dev"}, @ip, _headers, _body, _deadline, _limit ->
      result = %{
        url: @source,
        title: "Jido",
        description: "Fallback",
        highlights: %{code: "SUCCESS", highlights: ["Source passage"]}
      }

      {:ok, %{status: 200, headers: [], body: Jason.encode!(%{results: [result]})}}
    end)

    expect(Transport, :get, fn %{host: "hexdocs.pm"}, @ip, headers, _deadline, _limit ->
      refute List.keymember?(headers, "authorization", 0)
      {:ok, %{status: 200, headers: [{"content-type", "text/plain"}], body: "An Agent processes a Signal in a Turn."}}
    end)

    expect(ReqLLM, :generate_text, 3, fn model, context, opts ->
      assert Enum.map(opts[:tools], & &1.name) == ["search_web", "web_fetch"]

      message =
        case ReqLLM.Context.to_list(context) |> List.last() do
          %{role: :user} ->
            call = ReqLLM.ToolCall.new("search", "search_web", Jason.encode!(%{query: "Jido"}))
            ReqLLM.Context.assistant("", tool_calls: [call])

          %{metadata: %{tool_output: %{"results" => [%{"url" => url, "snippet" => "Source passage"}]}}} ->
            call = ReqLLM.ToolCall.new("fetch", "web_fetch", Jason.encode!(%{url: url}))
            ReqLLM.Context.assistant("", tool_calls: [call])

          %{metadata: %{tool_output: %{"url" => url, "text" => text}}} ->
            assert url == @source
            ReqLLM.Context.assistant("#{text} Source: #{url}")
        end

      finish_reason = if message.tool_calls in [nil, []], do: :stop, else: :tool_calls

      {:ok,
       %ReqLLM.Response{
         id: "context-browser-response",
         model: model,
         context: context,
         finish_reason: finish_reason,
         message: message
       }}
    end)

    agent = ResearchAgent.instantiate!(id: "context-research")
    signal = ResearchAgent.request_signal!(%{input: "Explain an Agent Turn"})
    assert {:ok, _next, [%Jido.Agent.Directive.Reply{signal: reply}]} = ResearchAgent.cmd(agent, signal)
    assert %{status: :completed, output: output, tool_attempts: [_, _]} = reply.data
    assert output =~ @source
  end
end
