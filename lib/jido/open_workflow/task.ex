defmodule Jido.OpenWorkflow.Task do
  @moduledoc false

  use Jido.Action,
    name: "open_workflow_task",
    schema: Jido.Joi.map(),
    output_schema: Jido.Joi.map()

  alias Jido.Action.Output
  alias Jido.Agent.Directive
  alias Jido.{Error, Signal}
  alias Jido.OpenWorkflow.Expression

  @for_limit 64
  @validation_error "https://open-workflow-specification.org/spec/1.0.0/errors/validation"
  @expression_error "https://open-workflow-specification.org/spec/1.0.0/errors/expression"
  @communication_error "https://open-workflow-specification.org/spec/1.0.0/errors/communication"
  @runtime_error "https://open-workflow-specification.org/spec/1.0.0/errors/runtime"

  @impl Jido.Action
  def run(%{"operation" => "start", "raw" => raw, "spec" => spec, "next" => next}, _context) do
    state = %{
      "value" => raw,
      "workflow_input" => raw,
      "document" => spec["document"],
      "context" => %{},
      "frames" => [],
      "next" => next,
      "items" => [],
      "vars" => %{}
    }

    with {:ok, value} <- evaluate(spec["input"], raw, bindings(spec, state, raw), spec["path"]) do
      {:ok, %{state | "value" => value}}
    end
  end

  def run(%{"operation" => "finish", "spec" => spec, "state" => state}, _context) do
    with {:ok, value} <- evaluate(spec["output"], state["value"], bindings(spec, state, state["value"]), spec["path"]) do
      {:ok, if(is_map(value), do: value, else: Output.raw(value))}
    end
  end

  def run(%{"operation" => "noop"}, _context), do: {:ok, %{}}
  def run(%{"operation" => "bypass", "state" => state}, _context), do: {:ok, state}

  def run(%{"operation" => "task", "state" => state, "spec" => spec}, _context) do
    raw = state["value"]
    bindings = bindings(spec, state, raw)

    with {:ok, enabled} <- condition(spec["guard"], raw, bindings, spec["path"]) do
      if enabled do
        run_enabled_task(spec, state, raw, bindings)
      else
        {:ok, %{state | "next" => spec["skip"]}}
      end
    end
  end

  def run(
        %{
          "operation" => "after_call",
          "state" => %{"pending" => %{"input" => input}} = state,
          "result" => result,
          "spec" => spec
        },
        _context
      ) do
    finish(spec, Map.delete(state, "pending"), input, unwrap(result), spec["next"])
  end

  def run(%{"operation" => "after_for", "state" => %{"loop_input" => input} = state, "spec" => spec}, _context) do
    finish(spec, Map.delete(%{state | "items" => []}, "loop_input"), input, state["value"], spec["next"])
  end

  def run(%{"operation" => "scope_start", "state" => state, "next" => next}, _context) do
    {:ok, %{state | "frames" => [], "next" => next}}
  end

  def run(%{"operation" => "catch_scope", "state" => state, "error" => error} = params, _context) do
    document = error_document(error)

    if document && Enum.all?(params["filter"], fn {key, value} -> Map.fetch(document, key) == {:ok, value} end) do
      vars = Map.put(state["vars"], params["binding"], document)
      {:ok, %{state | "frames" => [], "next" => params["next"], "vars" => vars}}
    else
      {:error, with_error_document(error, document)}
    end
  end

  def run(%{"operation" => "after_scope", "state" => prepared, "result" => result, "spec" => spec} = params, _context) do
    child = result["state"]

    next =
      case {child["next"], result["caught"]} do
        {"$end", _} -> "$end"
        {_, true} -> params["caught_next"]
        {_, false} -> spec["next"]
      end

    state = %{prepared | "context" => child["context"]}
    finish(spec, state, prepared["value"], child["value"], next)
  end

  def run(%{"operation" => "iteration", "state" => state, "item" => item, "index" => index, "loop" => loop}, context) do
    vars = Map.merge(state["vars"], %{loop["item"] => item, loop["index"] => index})

    with {:ok, result} <-
           run(%{"operation" => "task", "state" => %{state | "vars" => vars}, "spec" => loop["body"]}, context) do
      {:ok, %{result | "next" => state["next"], "vars" => state["vars"]}}
    end
  end

  defp run_enabled_task(spec, state, raw, bindings) do
    notify(spec, state["document"])

    with {:ok, input} <- evaluate(spec["input"], raw, bindings, spec["path"]) do
      execute(spec, state, input)
    end
  end

  defp execute(%{"kind" => "set"} = spec, state, input) do
    with {:ok, output} <- evaluate(spec["body"], input, bindings(spec, state, input), spec["path"]) do
      finish(spec, state, input, output, spec["next"])
    end
  end

  defp execute(%{"kind" => "enter"} = spec, state, input) do
    {:ok, %{state | "value" => input, "frames" => [input | state["frames"]], "next" => spec["next"]}}
  end

  defp execute(%{"kind" => "scope"} = spec, state, input) do
    {:ok, %{state | "value" => input, "next" => spec["next"]}}
  end

  defp execute(%{"kind" => "leave"} = spec, %{"frames" => [input | rest]} = state, _input) do
    finish(spec, %{state | "frames" => rest}, input, state["value"], spec["next"])
  end

  defp execute(%{"kind" => "switch"} = spec, state, input) do
    case select(spec["body"], input, bindings(spec, state, input), spec["path"]) do
      {:ok, next} -> finish(spec, state, input, input, next)
      {:error, _} = error -> error
    end
  end

  defp execute(%{"kind" => "raise"} = spec, state, input) do
    with {:ok, error} <- evaluate(spec["body"], input, bindings(spec, state, input), spec["path"]) do
      fault(Map.put_new(error, "instance", spec["path"]), :raised)
    end
  end

  defp execute(%{"kind" => "emit"} = spec, state, input) do
    with {:ok, properties} <- evaluate(spec["body"], input, bindings(spec, state, input), spec["path"]),
         {:ok, signal} <- build_signal(properties, spec["path"]),
         {:ok, result} <- finish(spec, state, input, Signal.Codec.to_map(signal), spec["next"]) do
      {:ok, result, [Directive.emit(signal, nil)]}
    end
  end

  defp execute(%{"kind" => "for"} = spec, state, input) do
    case evaluate(spec["body"], input, bindings(spec, state, input), spec["path"]) do
      {:ok, items} ->
        if is_list(items) and not List.improper?(items) and Enum.count_until(items, @for_limit + 1) <= @for_limit do
          {:ok, Map.put(%{state | "value" => input, "items" => items, "next" => spec["next"]}, "loop_input", input)}
        else
          fault(%{"type" => @validation_error, "status" => 400, "instance" => spec["path"]}, :for_collection_limit)
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp execute(%{"kind" => "call"} = spec, state, input) do
    with {:ok, params} <- evaluate(spec["body"], input, bindings(spec, state, input), spec["path"]),
         {:ok, params} <- bind_endpoint(spec["call_name"], params, input, spec["path"]) do
      {:ok, Map.put(%{state | "next" => spec["next"]}, "pending", %{"input" => input, "params" => params})}
    end
  end

  defp bind_endpoint("http", %{"endpoint" => %{"uri" => uri} = endpoint} = params, input, path)
       when is_binary(uri) do
    with {:ok, uri} <- expand_uri(uri, input, path) do
      {:ok, %{params | "endpoint" => %{endpoint | "uri" => uri}}}
    end
  end

  defp bind_endpoint("http", %{"endpoint" => uri} = params, input, path) when is_binary(uri) do
    with {:ok, uri} <- expand_uri(uri, input, path), do: {:ok, %{params | "endpoint" => uri}}
  end

  defp bind_endpoint(_name, params, _input, _path), do: {:ok, params}

  defp expand_uri(uri, input, path) do
    pattern = ~r/\{([a-zA-Z0-9_.-]+)\}/
    fields = Regex.scan(pattern, uri, capture: :all_but_first) |> List.flatten()
    data = if is_map(input), do: input, else: %{}

    if Enum.all?(fields, fn key -> is_binary(data[key]) or is_number(data[key]) end) do
      {:ok, Regex.replace(pattern, uri, fn _all, key -> URI.encode(to_string(data[key]), &URI.char_unreserved?/1) end)}
    else
      fault(%{"type" => @expression_error, "status" => 400, "instance" => path}, :invalid_uri_parameter)
    end
  end

  defp build_signal(properties, path) do
    case Signal.new(Map.put_new_lazy(properties, "time", &DateTime.utc_now/0)) do
      {:ok, signal} ->
        {:ok, signal}

      {:error, _reason} ->
        fault(
          %{"type" => @validation_error, "status" => 400, "instance" => path},
          :invalid_event
        )
    end
  end

  defp select([%{"guard" => guard, "next" => next} | rest], input, bindings, path) do
    case condition(guard, input, bindings, path) do
      {:ok, true} -> {:ok, next}
      {:ok, false} -> select(rest, input, bindings, path)
      {:error, _} = error -> error
    end
  end

  defp select([], _input, _bindings, _path), do: {:ok, nil}

  defp finish(spec, state, input, raw, next) do
    bindings = bindings(spec, state, input)

    with {:ok, value} <- evaluate(spec["output"], raw, %{bindings | output: raw}, spec["path"]),
         {:ok, context} <- export(spec["export"], state["context"], value, %{bindings | output: value}, spec["path"]) do
      {:ok, %{state | "next" => next, "value" => value, "context" => context}}
    end
  end

  defp export(nil, context, _value, _bindings, _path), do: {:ok, context}
  defp export(expression, _context, value, bindings, path), do: evaluate(expression, value, bindings, path)

  defp condition(nil, _data, _bindings, _path), do: {:ok, true}

  defp condition(expression, data, bindings, path) do
    with {:ok, value} <- evaluate(expression, data, bindings, path), do: {:ok, value == true}
  end

  defp evaluate(nil, data, _bindings, _path), do: {:ok, data}

  defp evaluate(expression, data, bindings, path) do
    case Expression.evaluate(expression, data, bindings) do
      {:ok, value} ->
        {:ok, value}

      {:error, reason} when reason in [:jq_unavailable, :jq_runner_failed] ->
        {:error, Error.config_error("Open Workflow could not run jq", %{path: path, ows_reason: reason})}

      {:error, reason} ->
        fault(%{"type" => @expression_error, "status" => 400, "instance" => path}, reason)
    end
  end

  defp bindings(spec, state, input) do
    Map.merge(state["vars"], %{
      input: input,
      context: state["context"],
      output: nil,
      task: %{name: spec["name"], reference: spec["path"]},
      workflow: %{definition: %{document: state["document"]}, input: state["workflow_input"]},
      runtime: %{name: "Jido"}
    })
  end

  defp notify(%{"kind" => "leave"}, _document), do: :ok

  defp notify(spec, document) do
    :telemetry.execute([:jido, :open_workflow, :task, :start], %{system_time: System.system_time()}, %{
      task: spec["name"],
      path: spec["path"],
      document: document
    })
  end

  defp unwrap(%Output{kind: kind, value: value}) when kind in [:raw, :preserve], do: value
  defp unwrap(value), do: value

  defp error_document(%Error.ValidationError{kind: :config}), do: nil

  defp error_document(%{details: details}) when is_map(details) do
    node = if is_binary(details[:node]), do: details[:node], else: ""
    instance = String.replace_suffix(node, "/$invoke", "")

    defaults = %{
      "type" => if(instance == node, do: @runtime_error, else: @communication_error),
      "status" => 500,
      "title" => "Workflow task failed",
      "instance" => instance
    }

    case details[:ows_error] do
      %{} = document -> Map.merge(defaults, document)
      _ when instance != node -> defaults
      _ -> nil
    end
  end

  defp error_document(_error), do: nil

  defp with_error_document(%{details: details} = error, document) when is_map(details) and is_map(document),
    do: %{error | details: Map.put(details, :ows_error, document)}

  defp with_error_document(error, _document), do: error

  defp fault(error, reason) do
    {:error, Error.execution_error("Open Workflow task faulted", %{ows_error: error, ows_reason: reason, retry: false})}
  end
end
