Code.require_file("catalog.exs", __DIR__)

alias Jido.Test.Perf.Catalog

case System.argv() do
  [id] -> IO.puts(Catalog.preview!(Catalog.load!(), id))
  _ -> Mix.raise("usage: MIX_ENV=test mix run --no-start test/perf/support/select.exs FAMILY_ID")
end
