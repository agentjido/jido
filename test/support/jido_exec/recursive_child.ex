defmodule Jido.Test.Exec.RecursiveChild do
  @moduledoc false
  alias Jido.Flow
  alias Jido.Flow.Ref

  @behaviour Jido.Flow

  @impl true
  def flow do
    Flow.new!(%{
      name: "recursive_child",
      components: [%{kind: :subflow, name: "child", flow: __MODULE__}],
      output: Ref.result("child")
    })
  end

  @impl true
  def validate_params(params), do: {:ok, params}

  @impl true
  def validate_output(output), do: {:ok, output}
end
