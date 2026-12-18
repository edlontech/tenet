defmodule Tenet.Discovery.ProjectionTest do
  use ExUnit.Case, async: true
  alias Tenet.Discovery.Projection

  test "IDs reset across traces and local positions retain original coordinates" do
    corpus = [[{:open, 2}, {:open, 3}, {:close, 2}], [{:open, 2}]]
    assert {:ok, {e, plan}} = Projection.traces(corpus, identity: &elem(&1, 1))
    assert [a, _, b] = e.groups
    assert a.rows == [[0, 0, 0, 0], [0, 1, 0, 1], [1, 1, 1, 1]]
    assert b.rows == [[0, 0, 0, 0], [0, 1, 0, 1]]
    refute a.complete
    assert %{trace: 1, id: 2, event: 3} = e.positions[{1, 2}]
    assert %{phase: :completion, event_count: 3} = e.positions[{1, 3}]
    assert {:ok, fresh} = Projection.fresh([[{:close, 2}, {:extra, 2}]], plan, complete: true)
    assert [%{complete: true, rows: [_, [1, 0, 1, 0], [1, 0, 1, 0]]}] = fresh.groups
    refute inspect(e) =~ "#Function"
  end

  test "invalid events, projections and missing identities cannot become facts" do
    for bad <- [
          [],
          [:flat],
          [[]],
          [[:ok | :bad]],
          [[:ok] | :bad],
          [[{:a}]],
          [[{:a, 9_007_199_254_740_992}]],
          [[:Bad]]
        ] do
      assert {:error, _} = Projection.traces(bad, [])
    end

    for opts <- [
          [identity: fn _ -> nil end],
          [identity: true],
          [complete: true, complete: false],
          [initial: %{}],
          [project: &Map.get/2],
          [initial: %{x: 1}, project: fn _, _ -> %{x: false} end],
          [initial: %{}, project: fn _, _ -> raise "SECRET" end]
        ] do
      assert {:error, reason} = Projection.traces([[:ok]], opts)
      refute inspect(reason) =~ "SECRET"
    end
  end

  test "projected integers and booleans are frozen separately" do
    assert {:ok, {e, plan}} =
             Projection.traces([[:go]],
               initial: %{n: 2, up: false},
               project: fn _, s -> %{n: s.n + 1, up: true} end
             )

    assert :aggregate_only in e.limitations
    assert :projected_facts in e.limitations

    assert {:ok, %{groups: [%{rows: [[0, 2, 0, 0], [1, 3, 1, 1]]}]}} =
             Projection.fresh([[:go]], plan, [])
  end
end
