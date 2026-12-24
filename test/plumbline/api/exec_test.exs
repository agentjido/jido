# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.ExecTest do
  use Plumbline.APICase, async: true

  public_api Jido.Exec do
    @function run: 1
    @function run: 2
    @function run: 3
    @spec compile(term(), keyword()) :: {:error, Exception.t()} | {:ok, Runic.Workflow.t()}
    @spec result(Runic.Workflow.t(), Runic.Workflow.Execution.t()) :: exec_result()
    @spec run(term(), keyword() | map() | nil, keyword() | map() | nil, keyword()) :: exec_result()
    @spec supports?(map(), capability()) :: boolean()
    @type capability() :: :waits
    @type exec_result() ::
            {:error, Exception.t() | term()}
            | {:handoff, Jido.Instruction.t(), [term()]}
            | {:ok, term(), [term()]}
            | {:ok, term()}
  end

  public_api Jido.Exec.Wait do
    @spec input(id(), Jido.Signal.t()) :: {:error, Exception.t()} | {:ok, input()}
    @spec matches?(t(), String.t(), map()) :: boolean()
    @spec new(map()) :: {:error, Exception.t()} | {:ok, t()}
    @spec next_deadline([t()]) :: nil | non_neg_integer()
    @struct execution_id: :required,
            id: :required,
            opened_at: :required,
            options: :required,
            path: :required
    @type candidate() :: %{input: input(), accepted_at: non_neg_integer(), order: non_neg_integer()}
    @type clock() :: (-> non_neg_integer()) | non_neg_integer()
    @type id() :: String.t()
    @type input() :: %{id: String.t(), wait_id: id(), event: String.t(), payload: map()}
    @type option() :: %{
            name: String.t(),
            event: String.t() | nil,
            match: map(),
            deadline: nil | non_neg_integer()
          }
    @type t() :: %Jido.Exec.Wait{
            execution_id: term(),
            id: id(),
            opened_at: non_neg_integer(),
            options: [option()],
            path: [String.t()]
          }
  end
end
