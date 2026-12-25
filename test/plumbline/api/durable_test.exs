# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.DurableTest do
  use Plumbline.APICase, async: true

  public_api Jido.Durable do
    @function list_executions: 1
    @function resume: 2
    @function signal: 4
    @function start: 3
    @spec delete(atom(), Jido.Durable.Ref.t()) :: :ok | {:error, term()}
    @spec inspect_execution(atom(), Jido.Durable.Ref.t()) ::
            {:error, term()} | {:ok, Jido.Durable.Inspection.t()}
    @spec list_executions(atom(), keyword()) ::
            {:error, term()} | {:ok, Jido.Durable.Discovery.page()}
    @spec ref(atom(), String.t()) :: {:error, term()} | {:ok, Jido.Durable.Ref.t()}
    @spec result(atom(), Jido.Durable.Ref.t()) :: Jido.Exec.exec_result()
    @spec resume(atom(), Jido.Durable.Ref.t(), keyword()) :: operation_result()
    @spec signal(atom(), Jido.Durable.Ref.t(), Jido.Exec.Wait.id(), Jido.Signal.t(), keyword()) ::
            operation_result()
    @spec start(atom(), term(), Jido.Signal.t(), keyword()) :: operation_result()
    @spec status(atom(), Jido.Durable.Ref.t()) :: operation_result()
    @type operation_result() :: {:error, term()} | {:ok, Jido.Durable.Status.t()}
  end

  public_api Jido.Durable.Discovery do
    @type entry() :: %{
            ref: Jido.Durable.Ref.t(),
            revision: non_neg_integer(),
            state: :completed | :failed | :prepared | :ready | :uncertain | :waiting,
            next_wake_at: nil | non_neg_integer()
          }
    @type page() :: %{entries: [entry()], next_cursor: binary() | nil}
  end

  public_api Jido.Durable.Inspection do
    @type input() :: %{id: String.t(), wait_id: String.t(), accepted_at: non_neg_integer()}
    @type resolution() :: %{
            wait_id: String.t(),
            path: [String.t()],
            selected: String.t(),
            resolved_at: non_neg_integer(),
            input_id: String.t() | nil
          }
    @type t() :: %{
            :ref => Jido.Durable.Ref.t(),
            :revision => non_neg_integer(),
            :fingerprint => String.t(),
            :compatibility => :compatible | :execution_definition_changed,
            optional(:state) => Jido.Durable.Status.state(),
            optional(:confirmed_paths) => [[String.t()]],
            optional(:waits) => [wait()],
            optional(:next_wake_at) => nil | non_neg_integer(),
            optional(:inputs) => [input()],
            optional(:resolutions) => [resolution()]
          }
    @type wait() :: %{
            id: String.t(),
            path: [String.t()],
            opened_at: non_neg_integer(),
            options: [%{name: String.t(), event: String.t() | nil, deadline: nil | non_neg_integer()}]
          }
  end

  public_api Jido.Durable.Ref do
    @spec new(atom(), String.t()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @struct id: :required, namespace: :required
    @type t() :: %Jido.Durable.Ref{id: String.t(), namespace: String.t()}
  end

  public_api Jido.Durable.Status do
    @struct next_wake_at: :optional, ref: :required, state: :required, waits: :required
    @type state() :: :completed | :failed | :ready | :running | :uncertain | :waiting
    @type t() :: %Jido.Durable.Status{
            next_wake_at: nil | non_neg_integer(),
            ref: Jido.Durable.Ref.t(),
            state: state(),
            waits: [Jido.Exec.Wait.t()]
          }
  end
end
