defmodule Tenet.Discovery.ModelTest do
  use ExUnit.Case, async: true
  alias Tenet.Discovery.Projection
  @model "test/fixtures/explore.qnt"
  @opts [seed: 7, samples: 2, steps: 2]
  test "require a bounded campaign and explicit termination predicate" do
    for opts <- [
          [],
          [complete: true] ++ @opts,
          Keyword.put(@opts, :samples, 0),
          Keyword.put(@opts, :seed, -1),
          Keyword.put(@opts, :steps, 1001)
        ] do
      assert {:error, _} = Projection.model(@model, opts)
    end
  end

  @tag :quint
  test "init belongs to each walk, not its events" do
    project = fn state -> %{init: state["mbt::actionTaken"] == "init"} end

    assert {:ok, {e, plan}} =
             Projection.model(@model, [project: project, terminal?: fn _ -> true end] ++ @opts)

    assert e.source == :quint_sample
    assert length(e.groups) == 2

    for g <- e.groups do
      assert g.complete
      assert g.events == [0, 0]
      assert g.rows == [[0, 0, 1], [1, 1, 0], [2, 1, 0]]
    end

    assert {:error, {:projection, :missing_bridge}} = Projection.fresh([[:step]], plan, [])

    assert {:error, _} =
             Projection.fresh([[:step]], plan, initial: %{init: 0}, project: fn _, x -> x end)

    assert {:ok, _} =
             Projection.fresh([[:step]], plan,
               initial: %{init: true},
               project: fn _, _ -> %{init: false} end
             )

    assert {:ok, {plain, _}} = Projection.model(@model, @opts)
    assert :generic_step in plain.limitations
    refute hd(plain.groups).complete

    assert {:error, {:model, :invalid_sample}} =
             Projection.model(@model, [project: fn _ -> raise "SECRET" end] ++ @opts)

    assert {:error, _} = Projection.model("quint/tenet.qnt", @opts)
  end

  @tag :quint
  @tag :tmp_dir
  test "Quint action names keep their case; a lone action is flagged", %{tmp_dir: dir} do
    path = Path.join(dir, "camel.qnt")

    File.write!(path, """
    module camel {
      var n: int
      action init = n' = 0
      action addOne = n' = n + 1
      action reset = n' = 0
      action step = any { addOne, reset }
    }
    """)

    assert {:ok, {two, _}} = Projection.model(path, Keyword.put(@opts, :steps, 4))
    assert two.schema.tags == ["addOne", "reset"]
    refute :generic_step in two.limitations

    # Every step of this model records the parameterized action `take`.
    assert {:ok, {one, _}} = Projection.model("test/fixtures/lifecycle.qnt", @opts)
    assert one.schema.tags == ["take"]
    assert :generic_step in one.limitations
  end
end
