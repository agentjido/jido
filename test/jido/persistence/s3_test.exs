defmodule Jido.Persistence.S3Test do
  use ExUnit.Case, async: true

  alias Jido.Persistence.S3
  alias Jido.Test.Persistence.S3Client

  setup do
    store = start_supervised!({Elixir.Agent, fn -> %{} end})

    %{
      store: store,
      opts: [bucket: "jido-test", prefix: "case/", request_fn: S3Client.new(store)]
    }
  end

  test "binary key mapping, checksums, token CAS, and byte CAS", c do
    keys = ["", <<0, 255>>, "AA"]

    for key <- keys do
      assert {:error, :not_found} = S3.get(key, c.opts)
      assert :ok = S3.compare_and_swap(key, :not_found, <<0, 255>>, c.opts)
      assert {:ok, <<0, 255>>, token} = S3.get(key, c.opts)
      assert is_binary(token)

      assert {:error, {:rejected, :invalid_condition}} =
               S3.compare_and_swap(key <> "other", {:token, token}, "wrong-key", c.opts)

      assert {:error, {:rejected, :invalid_condition}} =
               S3.compare_and_swap(key, {:token, "malformed"}, "bad-token", c.opts)

      assert {:error, :conflict} = S3.compare_and_swap(key, :not_found, "wrong", c.opts)
      assert {:error, :conflict} = S3.compare_and_swap(key, "wrong", "wrong", c.opts)
      assert :ok = S3.compare_and_swap(key, {:token, token}, "second", c.opts)
      assert {:error, :conflict} = S3.compare_and_swap(key, {:token, token}, "stale", c.opts)
      assert :ok = S3.compare_and_swap(key, "second", "third", c.opts)
      assert {:ok, "third", _token} = S3.get(key, c.opts)
    end

    stored = Elixir.Agent.get(c.store, & &1)
    assert map_size(stored) == length(keys)
    assert Map.keys(stored) |> Enum.uniq() |> length() == length(keys)
    assert Enum.all?(Map.keys(stored), &String.starts_with?(&1, "case/k_"))
  end

  test "only one conditional create or update wins", c do
    results =
      1..4
      |> Task.async_stream(
        fn i -> S3.compare_and_swap("same", :not_found, <<i>>, c.opts) end,
        max_concurrency: 4
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &(&1 == :ok)) == 1
    assert Enum.count(results, &(&1 == {:error, :conflict})) == 3

    assert {:ok, _bytes, token} = S3.get("same", c.opts)

    results =
      1..4
      |> Task.async_stream(
        fn i -> S3.compare_and_swap("same", {:token, token}, <<i + 10>>, c.opts) end,
        max_concurrency: 4
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &(&1 == :ok)) == 1
    assert Enum.count(results, &(&1 == {:error, :conflict})) == 3

    assert {:ok, _bytes, stale} = S3.get("same", c.opts)
    assert :ok = S3.delete("same", c.opts)
    assert {:error, :conflict} = S3.compare_and_swap("same", {:token, stale}, "old", c.opts)
    assert {:error, :not_found} = S3.get("same", c.opts)
  end

  test "token updates use one conditional PUT without another GET", c do
    owner = self()
    client = Keyword.fetch!(c.opts, :request_fn)

    opts =
      Keyword.put(c.opts, :request_fn, fn request ->
        send(owner, {:s3_request, request})
        client.(request)
      end)

    assert :ok = S3.compare_and_swap("requests", :not_found, "first", opts)
    assert_receive {:s3_request, create}
    assert %{method: :put, retry: false, follow_redirects: false} = create
    assert create.headers["if-none-match"] == "*"
    checksum = :crypto.hash(:sha256, "first") |> Base.encode64()
    assert create.headers["x-amz-checksum-sha256"] == checksum

    refute_received {:s3_request, _}

    assert {:ok, "first", token} = S3.get("requests", opts)
    assert_receive {:s3_request, read}
    assert read.method == :get
    assert read.headers["x-amz-checksum-mode"] == "ENABLED"
    refute_received {:s3_request, _}

    assert :ok = S3.compare_and_swap("requests", {:token, token}, "second", opts)
    assert_receive {:s3_request, update}
    assert update.method == :put
    assert is_binary(update.headers["if-match"])
    assert update.headers["if-match"] != ""
    refute_received {:s3_request, _}

    assert :ok = S3.compare_and_swap("requests", "second", "third", opts)
    assert_receive {:s3_request, byte_read}
    assert byte_read.method == :get
    assert_receive {:s3_request, byte_update}
    assert byte_update.method == :put
    assert is_binary(byte_update.headers["if-match"])
    refute_received {:s3_request, _}
  end

  test "read errors distinguish missing objects and reject corrupt data", c do
    read = fn response -> Keyword.put(c.opts, :request_fn, fn _ -> response end) end

    assert {:error, :not_found} = S3.get("key", read.({:ok, %{status: 404, code: "NoSuchKey"}}))

    assert {:error, :missing_bucket} =
             S3.get("key", read.({:ok, %{status: 404, code: "NoSuchBucket"}}))

    assert {:error, :not_found} =
             S3.get(
               "key",
               read.({:ok, %{status: 404, headers: %{"x-amz-delete-marker" => "true"}}})
             )

    assert {:error, :access_denied} = S3.get("key", read.({:ok, %{status: 403}}))
    assert {:error, {:s3_status, 404}} = S3.get("key", read.({:ok, %{status: 404}}))

    assert {:error, :missing_etag} =
             S3.get("key", read.({:ok, %{status: 200, body: "x", headers: %{}}}))

    assert {:error, :missing_checksum} =
             S3.get("key", read.({:ok, %{status: 200, body: "x", headers: %{"etag" => "v"}}}))

    assert {:error, :checksum_mismatch} =
             S3.get(
               "key",
               read.(
                 {:ok,
                  %{
                    status: 200,
                    body: "x",
                    headers: %{"etag" => "v", "x-amz-checksum-sha256" => "bad"}
                  }}
               )
             )

    assert {:error, :invalid_s3_response} = S3.get("key", read.(:invalid))
  end

  test "write errors keep only documented conflicts and prewrite rejection certain", c do
    request = fn reply -> Keyword.put(c.opts, :request_fn, fn _ -> reply end) end

    assert {:error, :conflict} =
             S3.compare_and_swap(
               "key",
               :not_found,
               "value",
               request.({:ok, %{status: 412, code: "PreconditionFailed"}})
             )

    assert {:error, :conflict} =
             S3.compare_and_swap(
               "key",
               :not_found,
               "value",
               request.({:ok, %{status: 409, code: "ConditionalRequestConflict"}})
             )

    assert {:error, {:indeterminate, {:s3_status, 412}}} =
             S3.compare_and_swap("key", :not_found, "value", request.({:ok, %{status: 412}}))

    assert {:error, {:indeterminate, {:s3_status, 404}}} =
             S3.compare_and_swap(
               "key",
               :not_found,
               "value",
               request.({:ok, %{status: 404, code: "NoSuchBucket"}})
             )

    assert {:error, {:rejected, :bad_request}} =
             S3.compare_and_swap(
               "key",
               :not_found,
               "value",
               request.({:error, {:rejected, :bad_request}})
             )

    assert {:error, {:indeterminate, :lost_reply}} =
             S3.compare_and_swap(
               "key",
               :not_found,
               "value",
               request.({:error, {:indeterminate, :lost_reply}})
             )

    assert {:error, {:indeterminate, :invalid_s3_response}} =
             S3.compare_and_swap("key", :not_found, "value", request.(:invalid))
  end

  test "put, delete and byte conditions map each S3 reply", c do
    reply = fn response -> Keyword.put(c.opts, :request_fn, fn _ -> response end) end

    assert {:error, :invalid_options} = S3.validate_options(:bad)
    assert :ok = S3.put("plain", "a", c.opts)
    assert {:ok, "a", _token} = S3.get("plain", c.opts)

    assert {:error, :conflict} = S3.compare_and_swap("plain", "other", "b", c.opts)
    assert {:error, :conflict} = S3.compare_and_swap("absent", "a", "b", c.opts)
    assert {:error, {:rejected, :invalid_condition}} = S3.compare_and_swap("plain", 7, "b", c.opts)
    assert {:error, {:rejected, :invalid_condition}} = S3.compare_and_swap("plain", {:token, "forged"}, "b", c.opts)
    assert {:error, {:rejected, :access_denied}} = S3.compare_and_swap("plain", "a", "b", reply.({:ok, %{status: 403}}))
    assert :ok = S3.compare_and_swap("plain", "a", "b", c.opts)
    assert {:ok, "b", _token} = S3.get("plain", c.opts)

    for {response, result} <- [
          {{:ok, %{status: 204}}, :ok},
          {{:ok, %{status: 403}}, {:error, :access_denied}},
          {{:ok, %{status: 500}}, {:error, {:s3_status, 500}}},
          {{:ok, %{}}, {:error, :invalid_s3_response}}
        ] do
      assert S3.delete("plain", reply.(response)) == result
    end

    assert {:error, {:indeterminate, :access_denied}} = S3.put("plain", "c", reply.({:ok, %{status: 403}}))
    assert {:error, {:indeterminate, :invalid_s3_response}} = S3.put("plain", "c", reply.({:ok, %{}}))
    assert {:error, :invalid_s3_response} = S3.get("plain", reply.({:ok, %{status: 200, body: nil}}))
    assert {:error, :missing_etag} = S3.get("plain", reply.({:ok, %{status: 200, body: "x", headers: nil}}))

    assert {:error, :missing_etag} =
             S3.get("plain", reply.({:ok, %{status: 200, body: "x", headers: [{"etag", :not_text}]}}))

    assert :ok = S3.delete("plain", c.opts)
    assert {:error, :not_found} = S3.get("plain", c.opts)
  end

  test "a lost write reply is not retried or turned into a conflict", c do
    {:ok, calls} = Elixir.Agent.start_link(fn -> 0 end)
    on_exit(fn -> if Process.alive?(calls), do: Elixir.Agent.stop(calls) end)
    client = Keyword.fetch!(c.opts, :request_fn)

    lost = fn request ->
      Elixir.Agent.update(calls, &(&1 + 1))
      assert {:ok, %{status: 200}} = client.(request)
      {:error, {:indeterminate, :lost_reply}}
    end

    opts = Keyword.put(c.opts, :request_fn, lost)

    assert {:error, {:indeterminate, :lost_reply}} =
             S3.compare_and_swap("lost", :not_found, "saved", opts)

    assert Elixir.Agent.get(calls, & &1) == 1
    assert {:ok, "saved", _token} = S3.get("lost", c.opts)
  end

  test "configuration, key length, object size, and request duration are bounded", c do
    assert {:error, :invalid_bucket} = S3.validate_options(request_fn: fn _ -> :ok end)
    assert {:error, :invalid_request_fn} = S3.validate_options(bucket: "test")
    assert {:error, :unknown_option} = S3.validate_options(c.opts ++ [endpoint: "other"])
    assert {:error, :duplicate_option} = S3.validate_options(c.opts ++ [bucket: "other"])

    assert {:error, :invalid_timeout} =
             S3.validate_options(Keyword.put(c.opts, :timeout_ms, :infinity))

    assert {:error, {:rejected, :object_too_large}} =
             S3.compare_and_swap("key", :not_found, :binary.copy("x", 5_000_001), c.opts)

    assert {:error, {:rejected, :object_key_too_long}} =
             S3.compare_and_swap(:binary.copy("x", 1_000), :not_found, "x", c.opts)

    blocked =
      Keyword.merge(c.opts,
        timeout_ms: 10,
        request_fn: fn _ ->
          receive do
            :never -> :ok
          end
        end
      )

    assert {:error, :timeout} = S3.get("key", blocked)

    assert {:error, {:indeterminate, :timeout}} =
             S3.compare_and_swap("key", :not_found, "x", blocked)
  end

  test "caller death stops an entered request worker", c do
    observer = self()

    opts =
      Keyword.merge(c.opts,
        timeout_ms: 60_000,
        request_fn: fn _request ->
          send(observer, {:s3_request_entered, self()})

          receive do
            :release -> {:error, :released}
          end
        end
      )

    caller = spawn(fn -> S3.get("owner-death", opts) end)
    caller_ref = Process.monitor(caller)
    on_exit(fn -> if Process.alive?(caller), do: Process.exit(caller, :kill) end)
    assert_receive {:s3_request_entered, worker}, 1_000
    worker_ref = Process.monitor(worker)
    on_exit(fn -> if Process.alive?(worker), do: Process.exit(worker, :kill) end)

    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^caller_ref, :process, ^caller, :killed}, 1_000
    assert_receive {:DOWN, ^worker_ref, :process, ^worker, _reason}, 1_000
  end

  test "request completion and timeout stop all request-owned processes", c do
    observer = self()

    for outcome <- [:complete, :timeout] do
      opts =
        Keyword.merge(c.opts,
          timeout_ms: if(outcome == :timeout, do: 1_000, else: 60_000),
          request_fn: fn _request ->
            {:links, links} = Process.info(self(), :links)
            send(observer, {:s3_request_entered, self(), links})

            receive do
              :release -> {:error, :controlled_result}
            end
          end
        )

      caller = spawn(fn -> send(observer, {:request_result, S3.get("cleanup", opts)}) end)
      on_exit(fn -> if Process.alive?(caller), do: Process.exit(caller, :kill) end)
      assert_receive {:s3_request_entered, worker, owned}, 1_000
      refs = for pid <- [worker | owned], do: {pid, Process.monitor(pid)}
      on_exit(fn -> Enum.each([worker | owned], &Process.exit(&1, :kill)) end)
      if outcome == :complete, do: send(worker, :release)

      expected = if outcome == :complete, do: :controlled_result, else: :timeout
      assert_receive {:request_result, {:error, ^expected}}, 2_000

      for {pid, ref} <- refs do
        assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 1_000
      end
    end
  end
end
