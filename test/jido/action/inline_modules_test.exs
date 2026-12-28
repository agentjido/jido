defmodule Jido.Test.InlineModulesTest do
  use ExUnit.Case, async: true, group: :inline_compiler

  alias Jido.Test.InlineModules

  test "cleanup removes only this suite's new owners and generated targets" do
    suite = __MODULE__
    owner = Module.concat(suite, NewOwner)
    existing = Module.concat(suite, Existing)
    target = Jido.Action.Generated.Inline.CleanupTest
    other = Jido.Action.Generated.Inline.OtherCleanupTest

    # ExUnit runs callbacks in reverse order. Inspect the modules after cleanup.
    on_exit(fn ->
      try do
        refute Code.ensure_loaded?(owner)
        refute Code.ensure_loaded?(target)
        assert Code.ensure_loaded?(other)
        assert Code.ensure_loaded?(existing)
      after
        Enum.each([owner, target, other, existing], &InlineModules.unload/1)
      end
    end)

    Module.create(existing, quote(do: :ok), __ENV__)
    InlineModules.cleanup_on_exit(suite, :action)
    Module.create(owner, quote(do: :ok), __ENV__)

    for {name, host} <- [{target, owner}, {other, OtherSuite}] do
      Module.create(name, quote(do: def(__jido_inline_action__(), do: {unquote(host), []})), __ENV__)
    end
  end
end
