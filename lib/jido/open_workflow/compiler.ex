defmodule Jido.OpenWorkflow.Compiler do
  @moduledoc false

  alias Jido.{Error, Expr, Flow}
  alias Jido.Flow.Ref
  alias Jido.OpenWorkflow.Task

  @document_name ~r/\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z/
  @task_limit 256
  @start "$input"
  @finish "$output"
  @end_marker "$end"
  @task_fields ~w(if input output export then metadata)
  @jq_variable ~r/\A[a-zA-Z_][a-zA-Z0-9_]*\z/
  @reserved_variables ~w(context input output task workflow runtime secrets authorization ENV ARGS)

  @doc false
  @spec lower(term(), keyword()) :: {:ok, map()} | {:error, Exception.t()}
  def lower(document, opts) do
    calls = registry(opts)
    validate_document(document)
    document = fields(document, ~w(document do input output evaluate), [])
    metadata = metadata(document["document"])
    evaluate_config(document["evaluate"])
    scope = %{path: ["do"], exit: nil, depth: 0, document: metadata, calls: calls}
    {first, nodes} = scope(document["do"], scope)

    spec = workflow_spec(document, metadata)
    start = step(@start, %{operation: :start, raw: Ref.input([]), spec: Map.delete(spec, :output), next: first})
    {components, previous} = lower_nodes(order(nodes), @start)

    finish =
      step(@finish, %{operation: :finish, spec: Map.drop(spec, [:document, :input]), state: Ref.result(previous)})

    {:ok,
     %{
       name: metadata["name"],
       components: Enum.map([start | components] ++ [finish], &portable_component/1),
       output: Ref.result(@finish)
     }}
  catch
    {:open_workflow, error} -> {:error, error}
  end

  defp validate_document(document) do
    case Expr.reduce(document, :ok, &document_value/3, max_nodes: 16_000, max_binary_bytes: 256_000) do
      {:ok, :ok} -> :ok
      {:error, %Expr.Error{path: path}} -> fail(path, :invalid_document, "expected bounded JSON data with UTF-8 keys")
    end
  end

  defp document_value(%{} = value, path, acc) when not is_struct(value) do
    case Enum.find(value, fn {key, _} -> not (is_binary(key) and String.valid?(key)) end) do
      nil -> {:cont, acc}
      {key, _} -> {:error, %Expr.Error{reason: :invalid_document, path: path ++ [key]}}
    end
  end

  defp document_value(value, path, acc) when is_binary(value) do
    if String.valid?(value), do: {:cont, acc}, else: {:error, %Expr.Error{reason: :invalid_document, path: path}}
  end

  defp document_value(value, _path, acc) when is_list(value) or is_number(value) or value in [true, false, nil],
    do: {:cont, acc}

  defp document_value(_value, path, _acc), do: {:error, %Expr.Error{reason: :invalid_document, path: path}}

  defp registry([]), do: %{}

  defp registry(calls: calls) when is_map(calls) and not is_struct(calls) do
    Enum.each(calls, fn
      {name, module} when is_binary(name) and is_atom(module) ->
        case Jido.Instruction.target_kind(module) do
          {:ok, :action} -> :ok
          _ -> fail(["calls", name], :invalid_registry, "expected a registered Jido Action module")
        end

      _ ->
        fail(["calls"], :invalid_registry, "expected call names mapped to Jido Action modules")
    end)

    calls
  end

  defp registry(calls: _),
    do: fail(["calls"], :invalid_registry, "expected call names mapped to Jido Action modules")

  defp registry(_opts), do: fail([], :invalid_options, "expected the optional calls registry")

  defp metadata(document) do
    path = ["document"]
    document = fields(document, ~w(dsl namespace name version title summary tags metadata), path)

    unless document["dsl"] == "1.1.0" do
      fail(path ++ ["dsl"], :unsupported_version, "expected Open Workflow DSL 1.1.0")
    end

    Enum.each(~w(namespace name), fn field ->
      name = document[field]

      unless is_binary(name) and Regex.match?(@document_name, name) do
        fail(path ++ [field], :invalid_document, "expected an Open Workflow name")
      end
    end)

    case Version.parse(string(document["version"], path ++ ["version"])) do
      {:ok, _version} -> document
      :error -> fail(path ++ ["version"], :invalid_document, "expected a semantic version")
    end
  end

  defp evaluate_config(nil), do: :ok

  defp evaluate_config(config) do
    path = ["evaluate"]
    config = fields(config, ~w(language mode), path)

    unless Map.get(config, "language", "jq") == "jq" and Map.get(config, "mode", "strict") == "strict" do
      fail(path, :unsupported_feature, "the supported profile uses jq with strict templates")
    end
  end

  defp workflow_spec(document, metadata) do
    %{
      name: metadata["name"],
      path: "",
      document: metadata,
      input: transform(document, "input", "from", []),
      output: transform(document, "output", "as", [])
    }
  end

  defp scope(tasks, %{path: path, exit: exit} = scope) do
    tasks = named_list(tasks, path)
    paths = Map.new(tasks, fn {name, _, task_path} -> {name, pointer(task_path)} end)
    ids = Enum.map(tasks, fn {_, _, task_path} -> pointer(task_path) end)

    nodes =
      tasks
      |> Enum.zip(Enum.drop(ids, 1) ++ [exit])
      |> Enum.flat_map(fn {{name, task, task_path}, following} ->
        id = paths[name]
        context = Map.merge(scope, %{path: task_path, id: id, following: following, paths: paths})
        lower_task(name, task, context)
      end)

    {hd(ids), nodes}
  end

  defp lower_task(name, task, context) do
    %{path: path, following: following, id: id, depth: depth} = context
    if depth > 8, do: fail(path, :unsupported_feature, "workflow nesting exceeds eight levels")
    kind = operation(task, path)
    fields(task, @task_fields ++ operation_fields(kind), path)
    next = target(Map.get(task, "then", "continue"), context, path ++ ["then"])

    spec = %{
      name: name,
      path: id,
      guard: optional_expression(task, "if", path),
      input: transform(task, "input", "from", path),
      output: transform(task, "output", "as", path),
      export: transform(task, "export", "as", path),
      next: next,
      skip: if(Map.has_key?(task, "if"), do: following)
    }

    task_nodes(kind, task, spec, context)
  end

  defp operation(task, path) do
    task = fields(task, :any, path)

    operations = Enum.filter(~w(set do switch raise call emit for fork listen run try wait), &Map.has_key?(task, &1))
    operations = if "for" in operations, do: List.delete(operations, "do"), else: operations

    case operations do
      [kind] when kind in ~w(set do switch raise call emit for try fork) -> kind
      [kind] -> fail(path ++ [kind], :unsupported_feature, "unsupported Open Workflow task")
      _ -> fail(path, :invalid_document, "expected exactly one Open Workflow task operation")
    end
  end

  defp operation_fields("call"), do: ~w(call with)
  defp operation_fields("for"), do: ~w(for do)
  defp operation_fields("try"), do: ~w(try catch)
  defp operation_fields(kind), do: [kind]

  defp task_nodes("set", %{"set" => value}, spec, %{path: path}) do
    unless is_binary(value) or is_map(value) do
      fail(path ++ ["set"], :invalid_document, "set requires an object or expression")
    end

    path = path ++ ["set"]
    body = if is_map(value), do: template(value, path), else: expression(value, path)
    [node(spec.path, Map.merge(spec, %{kind: :set, body: body}), [spec.next, spec.skip])]
  end

  defp task_nodes("raise", %{"raise" => raise_spec}, spec, %{path: path}) do
    path = path ++ ["raise"]
    raise_spec = fields(raise_spec, ["error"], path)

    unless is_map(raise_spec["error"]) do
      fail(path ++ ["error"], :unsupported_feature, "raise requires an inline error")
    end

    error_path = path ++ ["error"]
    error = fields(raise_spec["error"], ~w(type status instance title detail), error_path)
    string(error["type"], error_path ++ ["type"])

    unless is_integer(error["status"]),
      do: fail(error_path ++ ["status"], :invalid_document, "raise status requires an integer")

    body = template(error, error_path)
    [node(spec.path, Map.merge(spec, %{kind: :raise, body: body}), [spec.skip])]
  end

  defp task_nodes("switch", %{"switch" => cases}, spec, context) do
    cases =
      cases
      |> named_list(context.path ++ ["switch"])
      |> Enum.map(fn {_name, value, path} ->
        value = fields(value, ~w(when then), path)
        %{guard: optional_expression(value, "when", path), next: target(value["then"], context, path ++ ["then"])}
      end)

    {defaults, cases} = Enum.split_with(cases, &is_nil(&1.guard))

    if match?([_, _ | _], defaults),
      do: fail(context.path ++ ["switch"], :invalid_document, "switch has multiple defaults")

    body = cases ++ if(defaults == [], do: [%{guard: nil, next: spec.next}], else: defaults)
    [node(spec.path, Map.merge(spec, %{kind: :switch, body: body}), [spec.skip | Enum.map(body, & &1.next)])]
  end

  defp task_nodes("do", %{"do" => tasks}, spec, context) do
    close = spec.path <> "/$leave"
    child_scope = %{context | path: context.path ++ ["do"], exit: close, depth: context.depth + 1}
    {first, children} = scope(tasks, child_scope)

    [
      node(spec.path, Map.merge(spec, %{kind: :enter, next: first}), [first, spec.skip])
      | children
    ] ++ [node(close, Map.merge(spec, %{kind: :leave, guard: nil, input: nil}), [spec.next])]
  end

  defp task_nodes("try", %{"try" => tasks} = task, spec, context) do
    path = context.path ++ ["catch"]
    clause = fields(task["catch"], ~w(errors as do then), path)
    errors = fields(Map.get(clause, "errors", %{}), ["with"], path ++ ["errors"])
    filter = fields(Map.get(errors, "with", %{}), ~w(type status instance title detail), path ++ ["errors", "with"])
    binding = variable(Map.get(clause, "as", "error"), path ++ ["as"])

    caught_next =
      case Map.fetch(clause, "then") do
        {:ok, destination} -> target(destination, context, path ++ ["then"])
        :error -> spec.next
      end

    rescue_params = %{
      operation: :catch_scope,
      state: Ref.input(["input", "state"]),
      error: Ref.input(["error"]),
      filter: filter,
      binding: binding
    }

    body = syntax_scope(tasks, context, context.path ++ ["try"])

    handler =
      case Map.fetch(clause, "do") do
        {:ok, tasks} -> syntax_scope(tasks, context, path ++ ["do"])
        :error -> {nil, []}
      end

    branch = branch_flow(body, context, %{operation: :scope_start, state: Ref.input(["state"])})
    handler = branch_flow(handler, context, rescue_params)
    [scope_node(spec, [branch], handler, caught_next)]
  end

  defp task_nodes("fork", %{"fork" => fork}, spec, context) do
    path = context.path ++ ["fork"]
    fork = fields(fork, ~w(compete branches), path)

    unless fork["compete"] == true,
      do: fail(path, :unsupported_feature, "fork requires compete: true")

    branches = named_list(fork["branches"], path ++ ["branches"])
    if length(branches) > @task_limit, do: fail(path, :unsupported_feature, "too many fork branches")

    branches =
      Enum.map(branches, fn {name, task, location} ->
        branch_context = %{
          context
          | path: location,
            id: pointer(location),
            exit: nil,
            following: nil,
            depth: context.depth + 1
        }

        branch_context = %{branch_context | paths: %{name => branch_context.id}}
        body = {branch_context.id, lower_task(name, task, branch_context)}
        branch_flow(body, context, %{operation: :scope_start, state: Ref.input(["state"])})
      end)

    [scope_node(spec, branches, nil, spec.next)]
  end

  defp task_nodes("emit", %{"emit" => emit}, spec, %{path: path}) do
    path = path ++ ["emit"]
    emit = fields(emit, ["event"], path)
    event = fields(emit["event"], ["with"], path ++ ["event"])

    properties =
      fields(event["with"], ~w(id source type subject time datacontenttype dataschema data), path ++ ["event", "with"])

    unless Map.has_key?(properties, "source") and Map.has_key?(properties, "type") do
      fail(path ++ ["event", "with"], :invalid_document, "an event requires source and type")
    end

    body = template(properties, path ++ ["event", "with"])
    [node(spec.path, Map.merge(spec, %{kind: :emit, body: body}), [spec.next, spec.skip])]
  end

  defp task_nodes("for", %{"for" => loop} = task, spec, context) do
    path = context.path ++ ["for"]
    loop = fields(loop, ~w(in each at), path)
    item = variable(Map.get(loop, "each", "item"), path ++ ["each"])
    index = variable(Map.get(loop, "at", "index"), path ++ ["at"])
    if item == index, do: fail(path, :invalid_document, "for item and index names must differ")

    collection =
      case loop["in"] do
        items when is_list(items) -> template(items, path ++ ["in"])
        text -> expression(text, path ++ ["in"])
      end

    body_path = context.path ++ ["do"]

    body =
      case named_list(task["do"], body_path) do
        [{name, %{"set" => _} = body, location}] when not is_map_key(body, "then") ->
          local = %{context | id: pointer(location), path: location, following: nil, paths: %{}, exit: nil}
          [%{spec: body}] = lower_task(name, body, local)
          body

        _ ->
          fail(body_path, :unsupported_feature, "for requires one set task with implicit continuation")
      end

    reduce = spec.path <> "/$reduce"
    before = Map.merge(spec, %{kind: :for, next: reduce, body: collection})
    details = %{id: reduce, finish: spec, body: body, item: item, index: index}
    [node(spec.path, before, [spec.next, spec.skip]) |> Map.put(:reduce, details)]
  end

  defp task_nodes("call", %{"call" => name} = task, spec, context) do
    name = string(name, context.path ++ ["call"])

    action =
      Map.get(context.calls, name) ||
        fail(context.path ++ ["call"], :unsupported_feature, "call has no registered Action: " <> name)

    path = context.path ++ ["with"]
    params = task |> Map.get("with", %{}) |> fields(:any, path) |> template(path)
    invoke = spec.path <> "/$invoke"
    before = Map.merge(spec, %{kind: :call, call_name: name, next: invoke, body: params})
    [node(spec.path, before, [spec.next, spec.skip]) |> Map.put(:call, %{target: action, id: invoke, finish: spec})]
  end

  defp syntax_scope(tasks, context, path) do
    scope(tasks, %{context | path: path, exit: nil, depth: context.depth + 1})
  end

  defp branch_flow({first, nodes}, context, params) do
    start = step(@start, Map.put(params, :next, first))
    {components, previous} = lower_nodes(order(nodes), @start)

    case Flow.new(%{
           name: context.document["name"],
           components: Enum.map([start | components], &portable_component/1),
           output: %{"state" => Ref.result(previous), "caught" => params.operation == :catch_scope}
         }) do
      {:ok, flow} -> flow
      {:error, error} -> fail(context.path, :invalid_document, Exception.message(error))
    end
  end

  defp scope_node(spec, branches, handler, caught_next) do
    id = spec.path <> "/$scope"
    before = Map.merge(spec, %{kind: :scope, next: id})
    scoped = %{id: id, branches: branches, handler: handler, spec: spec, caught_next: caught_next}
    node(spec.path, before, [spec.next, spec.skip, caught_next]) |> Map.put(:scope, scoped)
  end

  defp node(id, spec, targets), do: %{id: id, spec: spec, targets: Enum.reject(targets, &(&1 in [nil, @end_marker]))}

  defp order(nodes) do
    if Enum.count_until(nodes, @task_limit + 1) > @task_limit,
      do: fail(["do"], :unsupported_feature, "workflow exceeds 256 task components")

    index = Map.new(nodes, &{&1.id, &1})

    {_, ordered} =
      Enum.reduce(Enum.reverse(nodes), {%{}, []}, fn node, acc ->
        visit(node.id, index, acc)
      end)

    ordered
  end

  defp visit(id, nodes, {seen, ordered} = acc) do
    node = Map.fetch!(nodes, id)

    case seen[id] do
      :complete ->
        acc

      :active ->
        fail([node.spec.path], :cyclic_control_flow, "named task transitions contain a cycle")

      nil ->
        {seen, ordered} = Enum.reduce(node.targets, {Map.put(seen, id, :active), ordered}, &visit(&1, nodes, &2))
        {Map.put(seen, id, :complete), [node | ordered]}
    end
  end

  defp lower_nodes(nodes, first) do
    Enum.flat_map_reduce(nodes, first, fn node, previous ->
      params = %{operation: :task, state: Ref.result(previous), spec: node.spec}
      component = gate(node.id, node.id, previous, params)

      case node do
        %{call: call} -> lower_call(component, call)
        %{reduce: loop} -> lower_reduce(component, loop)
        %{scope: scoped} -> lower_scope(component, scoped)
        _ -> {[component], node.id}
      end
    end)
  end

  defp lower_scope(component, scoped) do
    state = Ref.result(component.name)

    run = %{
      name: scoped.id,
      kind: :scope,
      branches: scoped.branches,
      on_failure: scoped.handler,
      condition: active?(component.name, scoped.id),
      params: %{"state" => state}
    }

    close = scoped.id <> "/$result"

    params = %{
      operation: :after_scope,
      state: state,
      result: Ref.result(scoped.id),
      spec: scoped.spec,
      caught_next: scoped.caught_next
    }

    finish = gate(close, scoped.id, component.name, params)
    {[component, run, finish], close}
  end

  defp lower_reduce(component, loop) do
    state = Ref.result(component.name)

    reduce = %{
      name: loop.id,
      kind: :reduce,
      action: Task,
      collection: Ref.result(component.name, ["items"]),
      initial: state,
      params: %{
        operation: :iteration,
        state: Ref.accumulator(),
        item: Ref.item(),
        index: Ref.item_index(),
        loop: Map.take(loop, [:body, :item, :index])
      }
    }

    close = loop.id <> "/$result"
    params = %{operation: :after_for, state: Ref.result(loop.id), spec: loop.finish}
    finish = gate(close, loop.id, component.name, params)
    {[component, reduce, finish], close}
  end

  defp lower_call(component, call) do
    state = Ref.result(component.name)
    result = Ref.result(call.id)
    params = Ref.result(component.name, ["pending", "params"])
    invoke = gate(call.id, call.id, component.name, params, call.target, %{operation: :noop})
    close = call.id <> "/$result"
    finish_params = %{operation: :after_call, state: state, result: result, spec: call.finish}
    finish = gate(close, call.id, component.name, finish_params)
    {[component, invoke, finish], close}
  end

  # Stored Flows resolve atoms through the Catalog. Keep the generated task
  # parameters in JSON so only schemas and Action modules need registration.
  defp portable_component(%{kind: :choice} = component) do
    %{component | options: Enum.map(component.options, &portable_call/1), fallback: portable_call(component.fallback)}
  end

  defp portable_component(component), do: portable_call(component)

  defp portable_call(%{params: params} = call), do: %{call | params: portable_params(params)}

  defp portable_params(%Ref{} = ref), do: ref

  defp portable_params(%{} = params),
    do: Map.new(params, fn {key, value} -> {to_string(key), portable_params(value)} end)

  defp portable_params(values) when is_list(values), do: Enum.map(values, &portable_params/1)
  defp portable_params(value) when is_atom(value) and value not in [nil, true, false], do: Atom.to_string(value)
  defp portable_params(value), do: value

  defp step(name, params), do: %{name: name, kind: :step, action: Task, params: params}

  defp gate(name, expected, source, params, action \\ Task, fallback_params \\ nil) do
    fallback_params = fallback_params || %{operation: :bypass, state: Ref.result(source)}

    %{
      name: name,
      kind: :choice,
      options: [
        %{
          name: "active",
          condition: active?(source, expected),
          action: action,
          params: params
        }
      ],
      fallback: %{action: Task, params: fallback_params}
    }
  end

  defp active?(source, expected), do: Expr.new!(:==, [Ref.result(source, ["next"]), expected])

  defp target("end", _context, _path), do: @end_marker
  defp target("exit", context, _path), do: context.exit
  defp target("continue", context, _path), do: context.following

  defp target(name, context, path) do
    case Map.fetch(context.paths, name) do
      {:ok, id} -> id
      :error -> fail(path, :unknown_task, "transition must target a task in the current scope")
    end
  end

  defp optional_expression(data, key, path) do
    if Map.has_key?(data, key), do: expression(data[key], path ++ [key])
  end

  defp transform(data, key, field, path) do
    if Map.has_key?(data, key) do
      path = path ++ [key]
      value = fields(data[key], [field], path)

      case Map.fetch(value, field) do
        {:ok, object} when is_map(object) -> template(object, path ++ [field])
        {:ok, expression} -> expression(expression, path ++ [field])
        :error -> nil
      end
    end
  end

  defp expression(text, path), do: text |> string(path) |> text_value(path, :expression)

  defp template(value, path) when is_binary(value), do: text_value(value, path, :template)

  defp template(value, path) when is_map(value) do
    %{kind: :object, value: Map.new(value, fn {key, item} -> {key, template(item, path ++ [key])} end)}
  end

  defp template(value, path) when is_list(value) do
    %{kind: :list, value: Enum.with_index(value, &template(&1, path ++ [&2]))}
  end

  defp template(value, _path), do: %{kind: :literal, value: value}

  defp text_value(text, path, mode) do
    case String.trim(text) do
      "${" <> body ->
        unless String.ends_with?(body, "}"), do: fail(path, :invalid_document, "unclosed runtime expression")
        body |> binary_part(0, byte_size(body) - 1) |> String.trim() |> jq(path)

      filter when mode == :expression ->
        jq(filter, path)

      _ ->
        %{kind: :literal, value: text}
    end
  end

  defp jq("", path), do: fail(path, :invalid_document, "empty runtime expression")
  defp jq(filter, _path), do: %{kind: :jq, value: filter}

  defp named_list([_ | _] = items, path) do
    {items, _} =
      items
      |> Enum.with_index()
      |> Enum.map_reduce(MapSet.new(), fn {item, index}, seen ->
        case item do
          %{} when map_size(item) == 1 ->
            named_item(item, index, path, seen)

          _ ->
            fail(path ++ [index], :invalid_document, "expected one named item")
        end
      end)

    items
  end

  defp named_list(_, path), do: fail(path, :invalid_document, "expected a non-empty list of named items")

  defp named_item(item, index, path, seen) do
    [{name, value}] = Map.to_list(item)
    string(name, path ++ [index])
    location = path ++ [index, name]

    if MapSet.member?(seen, name),
      do: fail(location, :duplicate_task, "duplicate name in the current scope")

    if byte_size(pointer(location)) > 220,
      do: fail(location, :unsupported_feature, "workflow task path exceeds 220 bytes")

    {{name, value, location}, MapSet.put(seen, name)}
  end

  defp fields(value, allowed, path) when is_map(value) and not is_struct(value) do
    case allowed do
      :any ->
        value

      fields ->
        case Enum.sort(Map.keys(value) -- fields) do
          [] -> value
          [key | _] -> fail(path ++ [key], :unsupported_feature, "field outside the supported Open Workflow profile")
        end
    end
  end

  defp fields(_value, _allowed, path), do: fail(path, :invalid_document, "expected an object")

  defp variable(value, path) do
    value = string(value, path)

    if Regex.match?(@jq_variable, value) and value not in @reserved_variables,
      do: value,
      else: fail(path, :unsupported_feature, "binding needs an unreserved jq variable name")
  end

  defp string(value, _path) when is_binary(value) and byte_size(value) > 0, do: value
  defp string(_value, path), do: fail(path, :invalid_document, "expected a non-empty string")

  defp pointer(path) do
    Enum.map_join(path, fn part ->
      "/" <> (part |> to_string() |> String.replace("~", "~0") |> String.replace("/", "~1"))
    end)
  end

  defp fail(path, reason, message) do
    throw({:open_workflow, Error.validation_error(message, %{path: path, ows_reason: reason})})
  end
end
