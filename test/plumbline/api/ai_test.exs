# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.AiTest do
  use Plumbline.APICase, async: true

  public_api Jido.AI do
    @function generate_object: 3
    @spec generate_object(
            ReqLLM.generation_model_input(),
            Jido.AI.Context.t() | ReqLLM.Context.prompt(),
            Jido.Joi.schema(),
            keyword()
          ) :: {:error, term()} | {:ok, %{object: map(), usage: map()}}
  end

  public_api Jido.AI.Actions.Embed do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Agent do
    @macro __using__: 1
  end

  public_api Jido.AI.Agent.Plugin do
    @macro ai: 1
    @macro reasoning: 1
    @macro reasoning: 2
    @macro tools: 1
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.AI.Browser do
    @callback get(URI.t(), :inet.ip_address(), [{String.t(), String.t()}], integer(), pos_integer()) ::
                {:error, term()}
                | {:ok, %{status: pos_integer(), headers: [{String.t(), String.t()}], body: binary()}}
    @callback resolve(String.t()) :: {:error, term()} | {:ok, :inet.ip_address()}
  end

  public_api Jido.AI.Browser.Fetch do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Browser.Search do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Budget do
    @function before_model: 1
    @function remaining_elapsed_ms: 1
    @function resources: 1
    @function summary: 1
    @spec before_model(map(), integer()) :: check_result()
    @spec remaining_elapsed_ms(map(), integer()) :: nil | pos_integer()
    @spec resources(map(), integer()) :: check_result()
    @spec summary(map(), integer()) :: map()
    @type check_result() :: :ok | {:error, atom(), String.t()}
  end

  public_api Jido.AI.Context do
    @function complete: 2
    @function compose: 1
    @function new: 1
    @spec complete(t(), result(), keyword() | map()) :: {:error, term()} | {:ok, t()}
    @spec compose(String.t() | [ReqLLM.Message.ContentPart.t()], keyword()) :: {:error, term()} | {:ok, t()}
    @spec new(ReqLLM.Context.t(), keyword() | map()) :: {:error, term()} | {:ok, t()}
    @spec prepare(t(), keyword()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Jido.Joi.schema()
    @spec transform(t(), String.t(), (ReqLLM.Context.t() ->
                                        ReqLLM.Context.t() | {:ok, ReqLLM.Context.t()})) ::
            {:error, term()} | {:ok, t()}
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct completed_at_ms: :optional,
            created_at_ms: :required,
            digest: :optional,
            id: :required,
            metadata: :optional,
            operations: :optional,
            prepared_at_ms: :optional,
            request: :required,
            result: :optional,
            stage: :optional,
            version: :optional
    @type request() :: %{
            model: ReqLLM.generation_model_input() | nil,
            context: ReqLLM.Context.t(),
            options: keyword()
          }
    @type result() :: nil | {:error, term()} | {:ok, ReqLLM.Response.t()}
    @type t() :: %Jido.AI.Context{
            completed_at_ms: integer() | nil | nil,
            created_at_ms: integer(),
            digest: binary() | nil | nil,
            id: binary(),
            metadata: map(),
            operations: map(),
            prepared_at_ms: integer() | nil | nil,
            request: %{context: any(), model: any() | nil | nil, options: [any()]},
            result: any() | nil,
            stage: :completed | :open | :prepared,
            version: integer()
          }
  end

  public_api Jido.AI.Context.Snapshot do
    @spec decode!(String.t()) :: map()
    @spec decode(String.t()) :: {:error, term()} | {:ok, map()}
    @spec diff(t(), t()) :: map()
    @spec encode(t()) :: String.t()
    @spec schema() :: Jido.Joi.schema()
    @spec to_map(t()) :: map()
    @struct captured_at_ms: :required,
            content: :optional,
            context_id: :required,
            digest: :optional,
            metadata: :optional,
            operations: :optional,
            request: :optional,
            response: :optional,
            shape: :optional,
            stage: :required,
            type: :optional,
            version: :optional
    @type t() :: %Jido.AI.Context.Snapshot{
            captured_at_ms: integer(),
            content: :full | :none | :redacted,
            context_id: binary(),
            digest: binary() | nil | nil,
            metadata: map(),
            operations: map(),
            request: map(),
            response: any() | nil,
            shape: map(),
            stage: :completed | :open | :prepared,
            type: binary(),
            version: integer()
          }
  end

  public_api Jido.AI.InferenceClient do
    @callback compact_context(model(), prompt(), keyword()) :: result(term())
    @callback embed(ReqLLM.model_input(), String.t() | [String.t()], keyword()) :: result(term())
    @callback evaluate(ReqLLM.model_input(), term(), map(), keyword()) :: result(ReqLLM.Response.t())
    @callback evaluation_models() :: [String.t()]
    @callback generate_image(model(), term(), keyword()) :: result(term())
    @callback generate_object(generation_model(), prompt(), term(), keyword()) ::
                result(ReqLLM.Response.t())
    @callback generate_text(generation_model(), prompt(), keyword()) :: result(ReqLLM.Response.t())
    @callback generate_text(generation_model(), prompt(), keyword(), binding_ref()) ::
                result(ReqLLM.Response.t())
    @callback generate_video(model(), term(), keyword()) :: result(term())
    @callback ocr(ReqLLM.model_input(), binary(), keyword()) :: result(term())
    @callback ocr_file(ReqLLM.model_input(), Path.t(), keyword()) :: result(term())
    @callback query_video(model(), String.t(), keyword()) :: result(term())
    @callback rerank(ReqLLM.model_input(), keyword()) :: result(term())
    @callback retrieve_video_file(model(), String.t() | integer(), keyword()) :: result(term())
    @callback speak(ReqLLM.model_input(), String.t(), keyword()) :: result(term())
    @callback speak_detailed(ReqLLM.model_input(), String.t(), keyword()) :: result(term())
    @callback stream_image(model(), term(), keyword()) :: result(term())
    @callback stream_object(generation_model(), prompt(), term(), keyword()) ::
                result(ReqLLM.StreamResponse.t())
    @callback stream_text(generation_model(), prompt(), keyword()) ::
                result(ReqLLM.StreamResponse.t())
    @callback stream_text(generation_model(), prompt(), keyword(), binding_ref()) ::
                result(ReqLLM.StreamResponse.t())
    @callback transcribe(ReqLLM.model_input(), term(), keyword()) :: result(term())
    @callback transcribe_detailed(ReqLLM.model_input(), term(), keyword()) :: result(term())
    @callback upload_video_file(model(), binary(), keyword()) :: result(term())
    @callback wait_video(model(), String.t(), keyword()) :: result(term())
    @optional_callbacks generate_text: 4
    @optional_callbacks stream_text: 4
    @type binding_ref() :: {String.t(), pos_integer()}
    @type generation_model() :: ReqLLM.generation_model_input()
    @type model() :: ReqLLM.model_input()
    @type prompt() :: ReqLLM.Context.prompt()
    @type result(response) :: {:error, term()} | {:ok, response}
  end

  public_api Jido.AI.InferenceClient.ReqLLM do
  end

  public_api Jido.AI.InferenceClient.Selection do
    @function client!: 0
    @spec client!(map()) :: module()
  end

  public_api Jido.AI.Reasoning do
    @spec explain(module()) :: map()
    @spec preflight(module(), keyword() | map()) :: {:error, term()} | {:ok, map()}
    @spec root(module()) :: module()
  end

  public_api Jido.AI.Reasoning.Actions.CallModel do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.DecideInput do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.ExpandDecision do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.FinalizeTurn do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.GuardInput do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.GuardOutput do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.ProjectConversation do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.RecordModelAttempt do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Actions.StartRequest do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Adaptive do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Adaptive.Actions.Expand do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Adaptive.Actions.Select do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.AlgorithmOfThoughts do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec default_instructions() :: String.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.AlgorithmOfThoughts.Actions.Complete do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.AlgorithmOfThoughts.ModelRound do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ChainOfDraft do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec default_instructions() :: String.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ChainOfDraft.Actions.Complete do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ChainOfDraft.ModelRound do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ChainOfThought do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec default_instructions() :: String.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ChainOfThought.Actions.Complete do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ChainOfThought.ModelRound do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.GraphOfThoughts do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec default_instructions() :: String.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.GraphOfThoughts.Actions.Advance do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.GraphOfThoughts.Actions.PrepareCall do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.GraphOfThoughts.ModelRound do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.Advance do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.DecideNext do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.DetectToolCycle do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.ExecuteTool do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.ExpandNext do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.FinishLoop do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.Initialize do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.RecordToolResults do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.RequestToolReview do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.ResolveToolReview do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Actions.Resume do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.Guards do
  end

  public_api Jido.AI.Reasoning.ReAct.ModelRound do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.ReAct.ToolReview do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.Result do
    @function blocked: 2
    @function completed: 1
    @function failed: 2
    @function new: 4
    @spec blocked(reason_code(), String.t(), map() | nil) :: t()
    @spec completed(term(), map() | nil) :: t()
    @spec failed(reason_code(), String.t(), map() | nil) :: t()
    @spec new(status(), term(), reason_code(), String.t() | nil, map() | nil) :: t()
    @type reason_code() :: atom()
    @type status() :: :blocked | :completed | :failed
    @type t() :: %{
            status: status(),
            output: term(),
            reason_code: reason_code(),
            reason: String.t() | nil,
            reasoning: map() | nil
          }
  end

  public_api Jido.AI.Reasoning.TRM do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec default_instructions() :: String.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TRM.Actions.Advance do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TRM.Actions.PrepareCall do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TRM.ModelRound do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TreeOfThoughts do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec default_instructions() :: String.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TreeOfThoughts.Actions.AcceptOutput do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TreeOfThoughts.Actions.PrepareCall do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TreeOfThoughts.Actions.SelectThoughts do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.Reasoning.TreeOfThoughts.ModelRound do
    @spec authoring_contract() :: map()
    @spec compiled() :: Runic.Workflow.t()
    @spec description() :: String.t() | nil
    @spec flow() :: Jido.Flow.t()
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Exec.exec_result()
    @spec schema() :: Jido.Action.schema()
    @spec step_action(String.t() | atom()) :: module()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.AI.RequestPolicy do
    @spec narrow(map(), map(), map()) :: map()
    @spec narrow_start(map(), map()) :: map()
  end

  public_api Jido.AI.Skill do
    @spec discover([Path.t()]) :: {:error, term()} | {:ok, [summary()]}
    @spec load([Path.t()], String.t()) ::
            {:error, term()}
            | {:ok, %{name: String.t(), description: String.t(), instructions: String.t()}}
    @spec source([Path.t()]) :: Jido.AI.ToolSource.spec()
    @type summary() :: %{name: String.t(), description: String.t()}
  end

  public_api Jido.AI.Thread.Projection do
    @function append: 2
    @function append: 3
    @function context: 1
    @function observe: 3
    @function observe: 4
    @spec append(Jido.Session.t(), ReqLLM.Message.t() | map(), map(), integer()) ::
            {:error, term()} | {:ok, Jido.Session.t()}
    @spec breakpoint(Jido.Session.t()) :: nil | non_neg_integer()
    @spec context(Jido.Session.t(), map()) :: {:error, :invalid_context} | {:ok, map()}
    @spec explain(Jido.Session.t(), map()) :: {:error, :invalid_context} | {:ok, map()}
    @spec messages(Jido.Session.t()) :: {:error, :invalid_context} | {:ok, [map()]}
    @spec observe(Jido.Session.t(), atom(), map(), map(), integer()) :: Jido.Session.t()
    @spec project(Jido.Session.t(), map()) :: {:error, :invalid_context} | {:ok, map()}
    @spec schema() :: Jido.Joi.schema()
    @spec window(Enumerable.t(), map()) :: {:error, term()} | {:ok, Jido.Session.t()}
  end

  public_api Jido.AI.ToolResult do
    @function normalize: 1
    @function project: 1
    @spec normalize(map(), pos_integer()) :: map()
    @spec project(term(), pos_integer()) :: {term(), map()}
  end

  public_api Jido.AI.ToolSource do
    @callback list_tools(config :: term(), context :: map()) ::
                {:error, term()} | {:ok, [definition()]}
    @callback run_tool(call(), config :: term(), context :: map()) ::
                {:error, term(), [term()]}
                | {:error, term()}
                | {:ok, term(), [term()]}
                | {:ok, term()}
    @spec from_context(map()) :: [spec()]
    @spec load(map()) :: {:error, term()} | {:ok, [tool()]}
    @spec run(map(), call(), map()) :: {:error, term()} | {:ok, term(), [term()]} | {:ok, term()}
    @type call() :: %{id: String.t(), name: String.t(), arguments: map()}
    @type definition() ::
            %{
              :name => String.t(),
              optional(:description) => String.t(),
              optional(:parameter_schema) => keyword() | map(),
              optional(:strict) => boolean(),
              optional(:provider_options) => keyword() | map()
            }
            | ReqLLM.Tool.t()
    @type spec() :: module() | {module(), term()}
    @type tool() :: %{
            kind: :source,
            name: String.t(),
            description: String.t(),
            parameter_schema: keyword() | map(),
            strict: boolean(),
            provider_options: keyword() | map(),
            source: %{module: module(), config: term()}
          }
  end

  public_api Jido.AI.Toolset do
    @function select: 1
    @spec definitions([runtime_tool()]) :: {:error, term()} | {:ok, [ReqLLM.Tool.t()]}
    @spec names([runtime_tool()]) :: [String.t()]
    @spec narrow_policy(map(), map()) :: map()
    @spec provider_tool_choice(atom(), non_neg_integer(), [runtime_tool()]) :: atom() | nil
    @spec requirement_satisfied?(atom(), non_neg_integer(), [runtime_tool()]) :: boolean()
    @spec resolve_call([runtime_tool()], map()) ::
            {:error, term()}
            | {:ok,
               %{
                 id: String.t(),
                 name: String.t(),
                 arguments: map(),
                 params: map(),
                 executor: map(),
                 tool: map(),
                 description: String.t()
               }}
    @spec select([runtime_tool()], map()) :: {:error, term()} | {:ok, map()}
    @spec validate(term()) :: :ok | {:error, term()}
    @spec validate_call([runtime_tool()], map()) :: :ok | {:error, term()}
    @type runtime_tool() :: Jido.AI.ToolSource.tool() | module()
  end

  public_api Jido.AI.Usage do
    @spec add(map(), map()) :: map()
    @spec cache_observation(map(), map(), integer()) :: map()
    @spec normalize(map() | term()) :: map()
    @spec zero() :: map()
  end
end
