if Code.ensure_loaded?(Ecto.Query) and Code.ensure_loaded?(Ecto.Adapters.SQL) do
  defmodule Jido.Persistence.Ecto.Executions do
    @moduledoc false
    import Ecto.Query, only: [from: 2]

    alias Jido.Persistence.Ecto.{Execution, ExecutionCheckpoint, ExecutionFact, ExecutionToolReceipt, ExecutionWait}

    # Each operation carries the exact execution key. A run ID identifies one
    # lifetime of that key. A delete and a subsequent start cannot share rows.
    def run(repo, source, opts, key, request) do
      names = Execution.tables(source, repo.__adapter__())

      db = %{
        repo: repo,
        opts: opts,
        key: key,
        roots: {names.executions, Execution},
        batches: {names.checkpoints, ExecutionCheckpoint},
        facts: {names.facts, ExecutionFact},
        waits: {names.waits, ExecutionWait},
        receipts: {names.receipts, ExecutionToolReceipt}
      }

      perform(db, request)
    end

    defp perform(db, :check_tables) do
      # Also check the fields. An incomplete migration cannot be used.
      for table <- [db.roots, db.batches, db.facts, db.waits, db.receipts] do
        db.repo.all(from(r in table, limit: 0), db.opts)
      end

      # Repo.config/0 omits options passed directly to start_link/1. Check
      # the running connection before relying on cascading deletes.
      if db.repo.__adapter__() == Ecto.Adapters.SQLite3 and
           db.repo.query!("PRAGMA foreign_keys", [], db.opts).rows != [[1]] do
        {:error, :execution_foreign_keys_required}
      else
        :ok
      end
    end

    defp perform(db, :root) do
      one(db, from(e in db.roots, where: e.key == ^db.key))
    end

    defp perform(db, {:insert, row}) do
      insert(db, db.roots, [Map.put(row, :key, db.key)], on_conflict: :nothing)
    end

    defp perform(db, {:snapshot, run, revision}) do
      # The head fixes the high water mark. Rows below it are immutable.
      # A concurrent delete can only cause an incomplete read, which fails
      # validation before the Worker starts.
      checkpoints = from(c in db.batches, where: c.run_id == ^run and c.revision <= ^revision, order_by: c.revision)

      {:ok,
       {db.repo.all(checkpoints, db.opts), values(db, db.facts, run, revision), values(db, db.waits, run, revision)}}
    end

    defp perform(db, {:fact, run, revision, hash}) do
      result =
        one(db, from(f in db.facts, where: f.run_id == ^run and f.revision <= ^revision and f.fact_hash == ^hash))

      case result do
        {:error, :not_found} ->
          one(db, from(w in db.waits, where: w.run_id == ^run and w.revision <= ^revision and w.fact_hash == ^hash))

        other ->
          other
      end
    end

    defp perform(db, {:receipt, run, slot}) do
      one(db, from(t in db.receipts, where: t.run_id == ^run and t.slot == ^slot))
    end

    defp perform(db, {:save_receipt, run, receipt}) do
      insert(db, db.receipts, [Map.put(receipt, :run_id, run)], on_conflict: :nothing)
    end

    defp perform(db, {:confirm, run, rev, token, digest}) do
      query =
        from(c in db.batches,
          join: e in ^db.roots,
          on: e.run_id == c.run_id and e.revision == c.revision and e.write_token == c.write_token,
          where:
            e.key == ^db.key and c.run_id == ^run and c.revision == ^rev and
              c.write_token == ^token and c.digest == ^digest,
          select: c.revision
        )

      one(db, query)
    end

    defp perform(db, {:append, cursor, fields, batch, facts, waits}) do
      # Acquire the same row as deletion first. No external work, codec or
      # Action runs in this transaction. A stale write rolls everything back.
      work = fn ->
        with {1, _} <- db.repo.update_all(current(db, cursor), [set: Map.to_list(fields)], db.opts),
             :ok <- insert(db, db.batches, [batch]),
             :ok <- insert(db, db.facts, facts),
             :ok <- insert(db, db.waits, waits) do
          {:ok, :saved}
        else
          {0, _} -> {:error, :conflict}
          {:error, _} = error -> error
        end
      end

      case db.repo.transact(work, db.opts) do
        {:ok, :saved} -> :ok
        {:error, _} = error -> error
      end
    end

    defp perform(db, {:delete, cursor}) do
      case db.repo.delete_all(current(db, cursor), db.opts) do
        {1, _} -> :ok
        {0, _} -> {:error, :conflict}
      end
    end

    defp current(db, cursor) do
      from(e in db.roots,
        where:
          e.key == ^db.key and e.run_id == ^cursor.run_id and
            e.revision == ^cursor.revision and e.write_token == ^cursor.write_token
      )
    end

    defp one(db, query) do
      case db.repo.one(query, db.opts) do
        nil -> {:error, :not_found}
        row -> {:ok, row}
      end
    end

    defp values(db, table, run, revision) do
      db.repo.all(
        from(f in table,
          where: f.run_id == ^run and f.revision <= ^revision,
          select: map(f, [:revision, :fact_hash, :digest])
        ),
        db.opts
      )
    end

    defp insert(db, table, rows, options \\ [])
    defp insert(_db, _table, [], _options), do: :ok

    defp insert(db, table, rows, options) do
      expected = length(rows)

      case db.repo.insert_all(table, rows, Keyword.merge(db.opts, options)) do
        {^expected, _} -> :ok
        {0, _} -> {:error, :conflict}
        _ -> {:error, {:indeterminate, :invalid_ecto_result}}
      end
    end
  end
end
