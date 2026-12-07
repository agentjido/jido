defmodule Jido.Plugin.Timer.Cancel do
  @moduledoc "Cancels one recurring Signal schedule."

  use Jido.Plugin.Timer.JobControl,
    typedoc: "A recurring schedule cancellation Directive.",
    validate_doc: "Validates one recurring schedule cancellation."
end
