defmodule Tenet.ModelCheckingIntegrationTest do
  use ExUnit.Case, async: false
  alias Tenet.ModelChecking.Trace
  @moduletag :quint
  @moduletag timeout: 180_000
  @model "test/fixtures/lifecycle.qnt"

  test "lifecycle needs no application fixture" do
    assert %{status: :checked, scope: :bounded, backend: "apalache", max_steps: 3} =
             Tenet.verify(@model, invariant: "safe", backend: :apalache, max_steps: 3)

    assert %{status: :error, reason: :deadlock, trace: :none} =
             Tenet.verify(@model, invariant: "safe", backend: :apalache, max_steps: 6)

    assert %{status: :reached, trace: %{kind: :finite}} =
             Tenet.witness(@model,
               observation: "cleanedAfterFailure",
               backend: :apalache,
               max_steps: 6
             )
  end

  @tag :tmp_dir
  test "unreached is not interrupted", %{tmp_dir: dir} do
    path = Path.join(dir, "positive.itf.json")
    opts = [observation: "replayed", backend: :apalache, save_to: path]

    assert %{status: :not_reached, save: :no_artifact} =
             Tenet.witness(@model, [max_steps: 2] ++ opts)

    refute File.exists?(path)
    assert %{status: :reached, save: :saved} = Tenet.witness(@model, [max_steps: 6] ++ opts)
    assert {:ok, %{"states" => [_ | _]}} = Trace.load(path)
  end
end
