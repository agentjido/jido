defmodule Jido.Plugin.Timer.Resume do
  @moduledoc "Resumes one paused recurring interval."

  use Jido.Plugin.Timer.JobControl,
    typedoc: "A recurring interval resume Directive.",
    validate_doc: "Validates one recurring interval resume."
end
