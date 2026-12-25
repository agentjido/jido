# The test environment also analyzes test/support, whose fixtures raise the
# test-only entries below. Other environments must not list them as unused.
test_support =
  if Mix.env() == :test do
    [
      # Fixtures in test/support declare mismatched Action callbacks at these `use` sites.
      {"lib/jido/action.ex", :callback_type_mismatch, 69},
      {"lib/jido/action.ex", :callback_type_mismatch, 92},
      {"lib/jido/action.ex", :callback_type_mismatch, 107},
      {"test/support/jido_action/fixtures/failures.ex", :invalid_contract, 65},
      {"test/support/jido_action/fixtures/failures.ex", :invalid_contract, 90},
      {"test/support/jido_action/fixtures/failures.ex", :invalid_contract, 105},
      {"test/support/jido_action/fixtures/failures.ex", :callback_type_mismatch, 12},
      {"test/support/jido_action/fixtures/failures.ex", :no_return, 79},
      {"test/support/jido_exec/runner_harness.ex", :pattern_match_cov, 276},
      {"test/support/jido_flow/component.ex", :call, 173}
    ]
  else
    []
  end

[
  # ETS can change table protection in OTP 27 and 29. The Erlang spec lists only heir options.
  {"lib/jido/telemetry/ai/correlation_store.ex", :call, 177},
  {"lib/jido/telemetry/open_telemetry.ex", :pattern_match_cov, 364}
] ++ test_support
