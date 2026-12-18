defmodule Tenet.DiscoveryTest do
  use ExUnit.Case, async: false
  @model "test/fixtures/explore.qnt"

  test "invalid options and missing Quint never produce discoveries" do
    for opts <- [
          [families: []],
          [families: [:bad]],
          [families: [:precedence, :precedence]],
          [families: [:precedence], families: [:exclusion]],
          [contract: "SECRET"],
          [assumptions: ["bad name"]],
          [steps: 2]
        ] do
      assert %{status: :error} = Tenet.discover([[:go]], opts)
    end

    assert %{status: :error} = Tenet.discover(@model)
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", "")
    assert %{status: :error, stage: :run} = Tenet.discover([[:go]])
  end

  @tag :quint
  test "hypotheses include exceptions without a proposed contract" do
    r = Tenet.discover([[:attach, :detach], [:detach]], assumptions: [:single])
    assert r.status == :completed
    assert r.source == :elixir_trace
    assert length(r.families) == 5

    assert Enum.any?(
             r.contradicted,
             &(&1.expression == "attach before detach" and &1.witness.trace == 2)
           )

    model = Tenet.discover(@model, seed: 7, samples: 1, steps: 2)
    assert %{source: :quint_sample, status: :completed, counts: %{states: 3}} = model
    tags = [:a, :b, :c, :d, :e, :f, :g, :h, :i, :j]
    assert %{status: :error, reason: :candidate_budget} = Tenet.discover([tags])
  end
end
