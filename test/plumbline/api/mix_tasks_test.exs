defmodule Jido.PublicAPI.MixTasksTest do
  use Plumbline.APICase, async: true

  public_api Mix.Tasks.Jido.Persistence.Export do
  end

  public_api Mix.Tasks.Jido.Persistence.Inspect do
  end
end
