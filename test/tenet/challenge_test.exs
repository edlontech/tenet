defmodule Tenet.ChallengeTest do
  use ExUnit.Case, async: true
  alias Tenet.Discovery.Report
  @model "test/fixtures/explore.qnt"

  test "serialized data is not a plan" do
    assert %{status: :error} = Tenet.challenge(%{"version" => 1}, [[:a]])
  end

  @tag :quint
  test "fresh traces cannot retrain the report" do
    r = Tenet.discover([[:a, :b, :c], [:a, :c]], families: [:precedence], complete: true)
    before = Report.public(r)
    assert [%{key: mixed, expression: "b before c"}] = r.contradicted
    check = Tenet.challenge(r, [[:c, :b, :extra]])
    assert check.status == :contradicted
    assert check.completion.prefix == 1
    assert Enum.map(check.findings, & &1.key) == Enum.map(r.supported, & &1.key)
    assert Enum.all?(check.findings, &(&1.status == :contradicted))

    assert %{status: :supported, findings: [%{key: ^mixed}]} =
             Tenet.challenge(r, [[:b, :c], [:a]], only: [mixed])

    assert %{status: :inconclusive} = Tenet.challenge(r, [[:a]], only: [mixed])
    assert %{status: :inconclusive} = Tenet.challenge(r, [[:a]], only: [])
    assert %{status: :error} = Tenet.challenge(r, [[:a]], only: ["missing"])
    assert %{status: :error} = Tenet.challenge(r, [[:a]], only: [], only: [])
    assert %{status: :error} = Tenet.challenge(before, [[:a]])
    assert before == Report.public(r)
  end

  @tag :quint
  test "held-out registrations retain their original positions and scope" do
    r =
      Tenet.discover([[{:attach, 1}, {:detach, 1}]],
        identity: &elem(&1, 1),
        families: [:precedence],
        assumptions: [:single]
      )

    fresh = [[{:other, 1}, {:detach, 2}, {:detach, 1}]]
    check = Tenet.challenge(r, fresh, assumptions: [:multiple])
    assert check.scope == :identity
    assert check.training_assumptions == ["single"]
    assert check.assumptions == ["multiple"]

    assert [%{status: :contradicted, counts: %{contradicted: 2}, witness: %{id: 2, event: 2}}] =
             check.findings

    assert %{status: :error} = Tenet.challenge(r, fresh, identity: fn _ -> 1 end)
  end

  @tag :quint
  test "a model fact needs a matching bridge; a candidate is not the contract" do
    r =
      Tenet.discover(@model,
        seed: 7,
        samples: 1,
        steps: 1,
        families: [:monotonicity],
        project: fn state -> %{client: String.to_integer(state["lastClient"]["#bigint"])} end
      )

    assert [%{key: key}] = r.supported
    actual = [[:one, :one]]
    assert %{status: :inconclusive, findings: [%{key: ^key}]} = Tenet.challenge(r, actual)

    assert %{status: :error} =
             Tenet.challenge(r, actual, initial: %{client: false}, project: fn _, s -> s end)

    assert %{status: :contradicted, training_source: :quint_sample} =
             Tenet.challenge(r, actual,
               initial: %{client: 1},
               project: fn _, _ -> %{client: 0} end
             )

    assert %{status: :supported} = Tenet.challenge(@model, actual)
  end

  @tag :quint
  test "fresh traces that never exercise a rule cannot support it" do
    count = fn tag, s -> if tag == :a, do: %{n: s.n + 1}, else: s end
    opts = [families: [:conservation, :exclusion, :monotonicity], complete: true]
    r = Tenet.discover([[:a, :b], [:c]], opts ++ [initial: %{n: 0}, project: count])
    families = fn findings -> findings |> Enum.map(& &1.family) |> Enum.uniq() |> Enum.sort() end
    assert families.(r.supported) == [:conservation, :exclusion, :monotonicity]

    # Unknown tags leave every counter, flag and projected number untouched.
    idle = Tenet.challenge(r, [[:d]], complete: true)
    assert idle.status == :inconclusive
    assert families.(idle.findings) == [:conservation, :exclusion, :monotonicity]

    assert Enum.all?(
             idle.findings,
             &match?(%{status: :inconclusive, counts: %{supported: 0, not_applicable: 1}}, &1)
           )

    assert %{status: :supported} = Tenet.challenge(r, [[:a, :b], [:c]], complete: true)
  end
end
