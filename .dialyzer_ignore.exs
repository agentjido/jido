[
  # OTP's `:ets.setopts/2` spec lists only `heir` options, but the ETS runtime
  # also changes table protection (checked on OTP 29). Shutdown makes the table
  # protected so no writer can add an entry after the drain. The spec is OTP's
  # and this repo cannot change it.
  {"lib/jido/telemetry/ai/correlation_store.ex", :call, 177}
]
