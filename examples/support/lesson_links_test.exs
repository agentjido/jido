defmodule Jido.Examples.LessonLinksTest do
  use ExUnit.Case, async: true

  @moduletag :integration
  @examples Path.expand("..", __DIR__)

  test "the index leads to each chapter and each chapter leads to its lessons" do
    index = links(@examples)

    for chapter <- Path.wildcard(Path.join(@examples, "[0-9][0-9]_*")) do
      assert Path.join(chapter, "README.md") in index, "Missing chapter link for #{chapter}"
      contents = links(chapter)
      entries = lessons(chapter)
      lesson_links = Map.new(entries, &{&1, links(&1)})

      for lesson <- entries do
        readme = Path.join(lesson, "README.md")
        assert readme in contents, "Missing lesson link for #{lesson}"
      end

      for [first, second] <- Enum.chunk_every(entries, 2, 1, :discard) do
        assert Path.join(second, "README.md") in lesson_links[first], "Missing link from #{first} to #{second}"
        assert Path.join(first, "README.md") in lesson_links[second], "Missing link from #{second} to #{first}"
      end
    end
  end

  test "lesson links resolve and include the code, tests, fixtures and shared files" do
    support = Path.join(@examples, "support")

    for lesson <- [support | lessons(Path.join(@examples, "[0-9][0-9]_*"))] do
      readme = Path.join(lesson, "README.md")
      body = File.read!(readme)
      guide = if lesson == support, do: body, else: reading_guide(body, readme)
      linked = links(lesson, guide)

      files =
        Path.wildcard(Path.join(lesson, "**/*"))
        |> Enum.filter(&(File.regular?(&1) and Path.basename(&1) != "README.md"))

      required =
        files
        |> Enum.filter(&String.ends_with?(&1, [".ex", ".exs"]))
        |> Enum.flat_map(&imports/1)

      missing = Enum.uniq(files ++ required) -- linked
      assert missing == [], "Missing guide links in #{readme} to #{inspect(missing)}"
    end
  end

  defp lessons(path), do: Path.wildcard(Path.join(path, "[0-9][0-9]_[0-9][0-9]_*"))

  defp reading_guide(body, readme) do
    assert [_, rest] = String.split(body, "\n## Read the code\n", parts: 2),
           "Missing Explorer reading guide in #{readme}"

    [guide | _] = String.split(rest, "\n## ", parts: 2)
    guide
  end

  defp links(path), do: links(path, File.read!(Path.join(path, "README.md")))

  defp links(path, body) do
    for [target] <- Regex.scan(~r/\]\(([^\s#:)]+)(?:#[^)]*)?\)/, body, capture: :all_but_first) do
      file = Path.expand(target, path)
      assert File.exists?(file), "Broken link in #{path}/README.md to #{target}"
      file
    end
  end

  defp imports(file) do
    for [path] <- Regex.scan(~r/Code\.require_file\("([^"]+)", __DIR__\)/, File.read!(file), capture: :all_but_first) do
      Path.expand(path, Path.dirname(file))
    end
  end
end
