Code.require_file("plumbline_coverage.exs", __DIR__)
options = Keyword.put(Mix.Project.config()[:test_coverage], :tool, Jido.CI.Coverage)
Mix.ProjectStack.merge_config(test_coverage: options)
Mix.Task.run("test", ["--cover" | Plumbline.Plugins.Mix.Test.Events.args()] ++ System.argv())
