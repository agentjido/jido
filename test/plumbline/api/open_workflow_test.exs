# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.OpenWorkflowTest do
  use Plumbline.APICase, async: true

  public_api Jido.OpenWorkflow do
    @function compile: 1
    @function from_yaml: 1
    @spec compile(map(), [option()]) :: {:error, Exception.t()} | {:ok, Jido.Flow.t()}
    @spec from_yaml(String.t(), [option()]) :: {:error, Exception.t()} | {:ok, Jido.Flow.t()}
    @type option() :: {:calls, %{optional(String.t()) => module()}}
  end

  public_api Jido.OpenWorkflow.Extension do
    @macro open_workflow: 1
    @macro open_workflow: 2
    @macro open_workflow_file: 1
    @macro open_workflow_file: 2
  end
end
