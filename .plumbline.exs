Code.require_file("checks/covenant.exs", __DIR__)

[
  :jido,
  # The offline property and fuzz proofs join the shared test run. Live and
  # service suites stay opt-in.
  {:test_suite,
   offline_proofs: [
     files: [
       "test/property/jido_expr/expression_contract_test.exs",
       "test/property/jido_joi/adapter_parity_test.exs"
     ],
     include: [:offline_proof],
     min: 2
   ]},
  Jido.Plumbline.CovenantContracts,
  Jido.Plumbline.CovenantAlignment
]
