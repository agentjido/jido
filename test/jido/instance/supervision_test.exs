defmodule Jido.Instance.SupervisionTest do
  use Jido.Test.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  describe "Jido supervisor" do
    @tag obligation: "jido.instance.I1"
    test "requires :name option" do
      assert {:error, %Jido.Error.ValidationError{}} = Jido.start_link([])
    end

    @tag obligation: ["jido.instance.I1", "jido.instance.I2"]
    test "can be used as a child spec" do
      name = :"test_jido_#{System.unique_integer([:positive])}"
      spec = Jido.child_spec(name: name)
      assert spec.id == name
      assert spec.type == :supervisor
      assert spec.shutdown == 10_000
    end

    @tag obligation: "jido.instance.I2"
    test "starts the instance with task and agent supervisors and a registry", %{jido: jido} = context do
      assert is_pid(Process.whereis(jido))

      {:ok, task} = Task.Supervisor.start_child(test_task_supervisor(context), fn -> :ok end)
      assert is_pid(task)

      reg = test_registry(context)
      {:ok, _} = Registry.register(reg, "test_key", :test_value)
      assert Registry.lookup(reg, "test_key") == [{self(), :test_value}]
      Registry.unregister(reg, "test_key")

      assert DynamicSupervisor.count_children(test_agent_supervisor(context)) == %{
               active: 0,
               specs: 0,
               supervisors: 0,
               workers: 0
             }
    end
  end
end
