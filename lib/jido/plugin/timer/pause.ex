defmodule Jido.Plugin.Timer.Pause do
  @moduledoc "Pauses one recurring interval without removing its definition."

  use Jido.Plugin.Timer.JobControl,
    typedoc: "A recurring interval pause Directive.",
    validate_doc: "Validates one recurring interval pause."
end
