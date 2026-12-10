defmodule Jido.Flow.DSL.Scope do
  @moduledoc false

  use Jido.Flow.DSL.Entity,
    node?: true,
    name: :__scope__,
    args: [:name, :__source__],
    identifier: :name,
    describe: "Runs a nested Flow or races nested Flows for the first successful result.",
    schema: [
      name: [type: :string, required: true, doc: "The unique component name."],
      branches: [type: {:list, :any}, required: true, doc: "The nested Flow values, in declared order."],
      on_failure: [type: :any, doc: "A Flow that receives the original input and the error if every branch fails."],
      condition: [type: :quoted, doc: "Condition for running the scope. Defaults to true."],
      params: [type: :quoted, doc: "An expression that supplies the same parameters to each branch."]
    ]
end
