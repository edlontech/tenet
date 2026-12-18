defmodule Tenet.Discovery.PagerTest do
  use ExUnit.Case, async: true
  alias Tenet.Discovery.Pager
  alias Tenet.Discovery.Projection
  @clean [:attach, :drain, :detach]

  @tag :quint
  @tag timeout: 120_000
  test "exception survives both page axes" do
    corpus = List.duplicate(@clean, 1000)
    {:ok, {clean, _}} = Projection.traces(corpus, [])
    {:ok, rules} = Pager.mine(clean, [:precedence])
    assert length(rules) == 3
    {:ok, {mixed, _}} = Projection.traces(List.replace_at(corpus, 998, [:attach, :detach]), [])
    assert {:ok, one} = Pager.mine(mixed, [:precedence])
    assert {:ok, ^one} = Pager.mine(mixed, [:precedence], 333, 3)

    assert [%{witness: %{trace: 999, event: 2}, counts: %{supported: 999, contradicted: 1}}] =
             Enum.filter(one, &(&1.status == :contradicted))
  end

  @tag :quint
  test "fresh checks use original coordinates and frozen descriptors" do
    opts = [identity: &elem(&1, 1)]
    {:ok, {e, plan}} = Projection.traces([[{:a, 1}, {:b, 1}]], opts)
    {:ok, [a]} = Pager.mine(e, [:precedence])
    {:ok, fresh} = Projection.fresh([[{:a, 1}, {:b, 2}, {:b, 1}]], plan, [])
    assert {:ok, [%{witness: %{id: 2, event: 2}}]} = Pager.check(fresh, [a.descriptor])
    {:ok, long} = Projection.fresh([List.duplicate({:x, 2}, 999) ++ [{:b, 2}]], plan, [])
    assert {:ok, [%{witness: %{event: 1000}}]} = Pager.check(long, [a.descriptor])
  end

  @tag :quint
  test "variation on a late page counts, oversized histories fail" do
    {:ok, {e, _}} =
      Projection.traces([[:a], [:b]],
        initial: %{x: 0},
        project: fn event, _ -> %{x: if(event == :a, do: 0, else: 1)} end
      )

    # The unchanged first trace is not applicable, so the opposite direction has no support.
    assert {:ok, [%{status: :supported, counts: %{supported: 1, not_applicable: 1}}] = result} =
             Pager.mine(e, [:monotonicity])

    assert {:ok, ^result} = Pager.mine(e, [:monotonicity], 1, 100)

    {:ok, {dense, _}} =
      Projection.traces([List.duplicate(:a, 1000)],
        initial: %{
          x: 9_007_199_254_740_991,
          y: 9_007_199_254_740_991,
          z: 9_007_199_254_740_991,
          w: 9_007_199_254_740_991
        },
        project: fn _, s -> s end
      )

    assert {:error, {:encode, :too_large}} = Pager.mine(dense, [:monotonicity])
  end
end
