defmodule Jido.Test.CovenantReachAlignment do
  @moduledoc """
  Validates Covenant component module ownership against `.reach.exs` layer definitions.
  """

  @legacy_prefixes ["jido_action.", "jido_ai."]
  @active_status_regex ~r/^[ \t]*(?:[-*+][ \t]+)?(?:\*\*status:\*\*|status:)[ \t]*active[ \t]*$/i
  @fence_regex ~r/^[ \t]*(`{3,}|~{3,})/

  @kind_order %{
    missing_module: 0,
    layer_mismatch: 1,
    cross_layer_component: 2,
    duplicate_owner: 3,
    legacy_component_id: 4
  }

  @type violation_kind ::
          :missing_module
          | :layer_mismatch
          | :cross_layer_component
          | :duplicate_owner
          | :legacy_component_id

  @type violation :: %{
          kind: violation_kind(),
          component: String.t(),
          module: String.t() | nil,
          resolved_layers: [atom()],
          conflict: String.t()
        }

  @type component_summary :: %{
          component: String.t(),
          path: Path.t(),
          modules: [String.t()],
          active?: boolean(),
          resolved_layers: [atom()]
        }

  @type report :: %{
          checked_components: non_neg_integer(),
          checked_modules: non_neg_integer(),
          components: [component_summary()],
          violations: [violation()]
        }

  @type option ::
          {:root, Path.t()}
          | {:reach_path, Path.t()}
          | {:contracts_dir, Path.t()}
          | {:module_exists?, (String.t() -> boolean())}

  @doc "Checks Covenant obligations against `.reach.exs` and returns `:ok` or `{:error, violations}`."
  @spec check(Path.t() | [option()]) :: :ok | {:error, [violation()]}
  def check(root_or_opts \\ ".")

  def check(root) when is_binary(root), do: check(root, [])

  def check(opts) when is_list(opts) do
    check(Keyword.get(opts, :root, "."), opts)
  end

  @doc "Checks Covenant obligations under `root` with optional overrides."
  @spec check(Path.t(), [option()]) :: :ok | {:error, [violation()]}
  def check(root, opts) when is_binary(root) and is_list(opts) do
    case report(root, opts) do
      %{violations: []} -> :ok
      %{violations: violations} -> {:error, violations}
    end
  end

  @doc "Analyzes Covenant obligations against `.reach.exs` and returns a structured report."
  @spec report(Path.t() | [option()]) :: report()
  def report(root_or_opts \\ ".")

  def report(root) when is_binary(root), do: report(root, [])

  def report(opts) when is_list(opts) do
    report(Keyword.get(opts, :root, "."), opts)
  end

  @doc "Analyzes Covenant obligations under `root` with optional overrides."
  @spec report(Path.t(), [option()]) :: report()
  def report(root, opts) when is_binary(root) and is_list(opts) do
    reach_path = Keyword.get(opts, :reach_path, Path.join(root, ".reach.exs"))
    contracts_dir = Keyword.get(opts, :contracts_dir, Path.join(root, "test/contracts"))
    module_exists? = Keyword.get(opts, :module_exists?, &default_module_exists?/1)

    layers = load_layers(reach_path)
    entries = load_components(contracts_dir, layers)

    violations =
      sort_violations(
        Enum.flat_map(entries, &component_violations(&1, module_exists?)) ++
          duplicate_owner_violations(entries, layers)
      )

    checked_modules =
      entries
      |> Enum.map(&length(&1.modules))
      |> Enum.sum()

    %{
      checked_components: length(entries),
      checked_modules: checked_modules,
      components: Enum.map(entries, &to_summary/1),
      violations: violations
    }
  end

  @doc "Loads layer definitions directly from a `.reach.exs` file."
  @spec load_layers(Path.t()) :: [{atom(), [String.t()]}]
  def load_layers(reach_path) when is_binary(reach_path) do
    {config, _binding} = Code.eval_file(reach_path)

    if Keyword.keyword?(config) do
      config
      |> Keyword.get(:layers, [])
      |> Enum.map(fn {layer, patterns} ->
        {layer, patterns |> List.wrap() |> Enum.map(&to_string/1)}
      end)
    else
      raise ArgumentError, "expected #{reach_path} to evaluate to a keyword list"
    end
  end

  @doc "Resolves all matching Reach layer names for a module name."
  @spec resolve_layers([{atom(), [String.t()]}], String.t()) :: [atom()]
  def resolve_layers(layers, module_name) when is_list(layers) and is_binary(module_name) do
    normalized = String.trim_leading(module_name, "Elixir.")

    matched =
      for {layer, patterns} <- layers,
          Enum.any?(patterns, &glob_match?(normalized, &1)),
          do: layer

    matched |> Enum.uniq() |> Enum.sort()
  end

  @doc "Formats alignment violations into a multi-line human-readable report."
  @spec format_violations([violation()]) :: String.t()
  def format_violations([]), do: "No Covenant <-> Reach alignment violations."

  def format_violations(violations) when is_list(violations) do
    Enum.map_join(violations, "\n", &format_violation/1)
  end

  defp load_components(contracts_dir, layers) do
    expanded_dir = Path.expand(contracts_dir)

    expanded_dir
    |> Path.join("**/*.obligations.md")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&load_component(&1, expanded_dir, layers))
    |> Enum.sort_by(& &1.component)
  end

  defp load_component(file_path, contracts_dir, layers) do
    content = File.read!(file_path)
    {yaml, body} = split_frontmatter(content, file_path)
    modules = yaml |> parse_frontmatter_modules(file_path) |> Enum.uniq()
    module_layers = Enum.map(modules, fn mod -> {mod, resolve_layers(layers, mod)} end)

    single_layers = for {_mod, [layer]} <- module_layers, do: layer
    resolved_layers = single_layers |> Enum.uniq() |> Enum.sort()

    %{
      component: component_id(contracts_dir, file_path),
      path: file_path,
      modules: modules,
      module_layers: module_layers,
      resolved_layers: resolved_layers,
      active?: active_obligations?(body)
    }
  end

  defp to_summary(entry) do
    %{
      component: entry.component,
      path: entry.path,
      modules: entry.modules,
      active?: entry.active?,
      resolved_layers: entry.resolved_layers
    }
  end

  defp component_id(contracts_dir, file_path) do
    relative = Path.relative_to(file_path, contracts_dir)
    {dirs, [filename]} = relative |> Path.split() |> Enum.split(-1)
    base = String.replace_suffix(filename, ".obligations.md", "")
    Enum.join(dirs ++ [base], ".")
  end

  defp split_frontmatter(content, path) do
    lines =
      content
      |> String.trim_leading("\uFEFF")
      |> String.split(["\r\n", "\n"])

    case lines do
      [first | rest] ->
        if String.trim(first) == "---" do
          extract_frontmatter_lines(rest, path)
        else
          {nil, content}
        end

      [] ->
        {nil, content}
    end
  end

  defp extract_frontmatter_lines(lines, path) do
    case Enum.split_while(lines, &(String.trim(&1) != "---")) do
      {yaml_lines, [_closing | body_lines]} ->
        {Enum.join(yaml_lines, "\n"), Enum.join(body_lines, "\n")}

      {_yaml_lines, []} ->
        raise ArgumentError, "unterminated YAML frontmatter in #{path}"
    end
  end

  defp parse_frontmatter_modules(nil, _path), do: []

  defp parse_frontmatter_modules(yaml, path) do
    if String.trim(yaml) == "" do
      []
    else
      decode_frontmatter_yaml(yaml, path)
    end
  end

  defp decode_frontmatter_yaml(yaml, path) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, %{"modules" => modules}} when is_list(modules) ->
        Enum.map(modules, &to_string/1)

      {:ok, %{"modules" => nil}} ->
        []

      {:ok, %{"modules" => other}} ->
        raise ArgumentError, "expected frontmatter modules in #{path} to be a list, got: #{inspect(other)}"

      {:ok, map} when is_map(map) ->
        []

      {:ok, nil} ->
        []

      {:ok, other} ->
        raise ArgumentError, "expected YAML mapping in #{path} frontmatter, got: #{inspect(other)}"

      {:error, reason} ->
        raise ArgumentError, "failed to parse YAML frontmatter in #{path}: #{inspect(reason)}"
    end
  end

  defp active_obligations?(body) do
    body
    |> String.split(["\r\n", "\n"])
    |> Enum.reduce_while({false, nil}, fn line, {_active?, fence} ->
      check_status_line(line, fence)
    end)
    |> elem(0)
  end

  defp check_status_line(line, fence) do
    case update_fence(line, fence) do
      {:fence, next_fence} ->
        {:cont, {false, next_fence}}

      :outside ->
        if Regex.match?(@active_status_regex, line) do
          {:halt, {true, nil}}
        else
          {:cont, {false, nil}}
        end
    end
  end

  defp update_fence(line, nil) do
    case Regex.run(@fence_regex, line) do
      [_, marker] -> {:fence, String.first(marker)}
      nil -> :outside
    end
  end

  defp update_fence(line, fence_char) do
    case Regex.run(@fence_regex, line) do
      [_, marker] ->
        if String.starts_with?(marker, fence_char), do: {:fence, nil}, else: {:fence, fence_char}

      nil ->
        {:fence, fence_char}
    end
  end

  defp component_violations(entry, module_exists?) do
    module_violations =
      Enum.flat_map(entry.module_layers, fn {module_name, matched_layers} ->
        missing_module_violations(entry.component, module_name, matched_layers, module_exists?) ++
          layer_mismatch_violations(entry.component, module_name, matched_layers)
      end)

    module_violations ++
      cross_layer_violations(entry) ++
      legacy_id_violations(entry)
  end

  defp missing_module_violations(component, module_name, matched_layers, module_exists?) do
    if module_exists?.(module_name) do
      []
    else
      [
        %{
          kind: :missing_module,
          component: component,
          module: module_name,
          resolved_layers: matched_layers,
          conflict: "listed module #{module_name} does not exist"
        }
      ]
    end
  end

  defp layer_mismatch_violations(_component, _module_name, [_single]), do: []

  defp layer_mismatch_violations(component, module_name, []) do
    [
      %{
        kind: :layer_mismatch,
        component: component,
        module: module_name,
        resolved_layers: [],
        conflict: "module #{module_name} does not match any Reach layer"
      }
    ]
  end

  defp layer_mismatch_violations(component, module_name, multiple) do
    [
      %{
        kind: :layer_mismatch,
        component: component,
        module: module_name,
        resolved_layers: multiple,
        conflict: "module #{module_name} matches multiple Reach layers: #{format_layers(multiple)}"
      }
    ]
  end

  defp cross_layer_violations(%{resolved_layers: [_, _ | _] = layers} = entry) do
    items = for {module_name, [layer]} <- entry.module_layers, do: "#{module_name} (#{layer})"
    breakdown = Enum.join(items, ", ")

    [
      %{
        kind: :cross_layer_component,
        component: entry.component,
        module: nil,
        resolved_layers: layers,
        conflict: "component spans multiple Reach layers (#{format_layers(layers)}): #{breakdown}"
      }
    ]
  end

  defp cross_layer_violations(_entry), do: []

  defp legacy_id_violations(entry) do
    if entry.active? and Enum.any?(@legacy_prefixes, &String.starts_with?(entry.component, &1)) do
      [
        %{
          kind: :legacy_component_id,
          component: entry.component,
          module: nil,
          resolved_layers: entry.resolved_layers,
          conflict: "active component #{entry.component} uses legacy ID prefix (expected jido.*)"
        }
      ]
    else
      []
    end
  end

  defp duplicate_owner_violations(entries, layers) do
    entries
    |> Enum.flat_map(fn entry ->
      Enum.map(entry.modules, fn module_name -> {module_name, entry.component} end)
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {module_name, owners} ->
      duplicate_owner_entry(module_name, Enum.sort(owners), layers)
    end)
  end

  defp duplicate_owner_entry(module_name, [_, _ | _] = owners, layers) do
    resolved_layers = resolve_layers(layers, module_name)
    owners_text = Enum.join(owners, ", ")

    [
      %{
        kind: :duplicate_owner,
        component: owners_text,
        module: module_name,
        resolved_layers: resolved_layers,
        conflict: "module #{module_name} is owned by multiple components: #{owners_text}"
      }
    ]
  end

  defp duplicate_owner_entry(_module_name, _single_owner, _layers), do: []

  defp sort_violations(violations) do
    Enum.sort_by(violations, fn violation ->
      {Map.fetch!(@kind_order, violation.kind), violation.component, violation.module || ""}
    end)
  end

  defp default_module_exists?(module_name) when is_binary(module_name) do
    normalized = String.trim_leading(module_name, "Elixir.")
    module = String.to_existing_atom("Elixir." <> normalized)
    Code.ensure_loaded?(module)
  rescue
    ArgumentError -> false
  end

  defp glob_match?(value, pattern) do
    regex_source =
      pattern
      |> Regex.escape()
      |> String.replace("\\*\\*", ".*")
      |> String.replace("\\*", "[^/]*")

    Regex.match?(~r/^#{regex_source}$/, value)
  end

  defp format_violation(violation) do
    module_part = if violation.module, do: " module=#{violation.module}", else: ""
    layers_part = " layers=[#{format_layers(violation.resolved_layers)}]"

    "[#{violation.kind}] component=#{violation.component}#{module_part}#{layers_part} — #{violation.conflict}"
  end

  defp format_layers(layers), do: Enum.map_join(layers, ", ", &Atom.to_string/1)
end
