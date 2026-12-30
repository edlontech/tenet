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

  test "an error names what to repair" do
    where = fn report -> {report.stage, report.reason} end
    boom = fn _, _ -> raise "SECRET" end
    campaign = [seed: 7, samples: 1, steps: 1]

    assert where.(Tenet.discover([:attach, :drain])) == {:projection, :invalid_corpus}
    assert where.(Tenet.discover([List.duplicate(:a, 1001)])) == {:projection, :invalid_trace}
    assert where.(Tenet.discover([[:Bad]])) == {:projection, :invalid_event}
    assert where.(Tenet.discover([[:a]], complete: 1)) == {:projection, :invalid_options}

    assert where.(Tenet.discover([[:a]], identity: fn _ -> nil end)) ==
             {:projection, :invalid_identity}

    assert where.(Tenet.discover([[:a]], initial: %{n: 0}, project: boom)) ==
             {:projection, :invalid_facts}

    assert where.(Tenet.discover("missing.qnt", campaign)) == {:model, :not_a_file}

    assert where.(Tenet.discover(@model, Keyword.put(campaign, :samples, 0))) ==
             {:model, :invalid_options}

    # A flat list is an input mistake, not a missing checker.
    assert where.(Tenet.challenge(@model, [:zero, :zero])) == {:input, :invalid_corpus}
    assert where.(Tenet.challenge("missing.qnt", [[:zero]])) == {:prepare, :not_a_file}

    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", "")
    assert where.(Tenet.discover([[:go]])) == {:run, :quint_not_found}
    assert where.(Tenet.discover(@model, campaign)) == {:model, :quint_not_found}
    assert where.(Tenet.challenge(@model, [[:zero]])) == {:prepare, :quint_not_found}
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

  @tag :quint
  test "an exceeded budget reports the candidate count and the limit" do
    tags = [:a, :b, :c, :d, :e, :f, :g, :h, :i, :j]

    assert %{reason: :candidate_budget, candidates: count, limits: %{candidates: 10_000}} =
             Tenet.discover([tags])

    assert count > 10_000
  end
end
