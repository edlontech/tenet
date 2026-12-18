defmodule Tenet.Discovery.ReportTest do
  use ExUnit.Case, async: true
  alias Tenet.Discovery.Report

  test "selection is private, key-based and opt-in for exceptions" do
    e = %{
      source: :elixir_trace,
      scope: :trace,
      assumptions: [],
      limitations: [],
      limits: %{},
      schema: %{tags: ["a", "b"], numbers: [], flags: []},
      groups: [],
      positions: %{},
      raw: "SECRET"
    }

    a = %{family: :precedence, left: [0], right: [1], timing: :always}
    b = %{a | left: [1], right: [0]}
    counts = %{supported: 999, contradicted: 1, inconclusive: 0, not_applicable: 0}

    bad = %{
      descriptor: b,
      status: :contradicted,
      counts: counts,
      witness: %{trace: 999, event: 2, raw: "SECRET"}
    }

    good = %{
      bad
      | descriptor: a,
        status: :supported,
        counts: %{counts | supported: 1000, contradicted: 0},
        witness: nil
    }

    r = Report.discovery(e, %{project: fn -> "SECRET" end}, [bad, good])
    assert r.status == :completed
    assert [%{key: key, counts: ^counts, expression: "b before a"}] = r.contradicted
    assert {:ok, {_, [^a]}} = Report.select(r, [])
    assert {:ok, {_, [^b]}} = Report.select(r, only: [key])
    assert {:error, _} = Report.select(r, only: ["no"])
    assert {:error, _} = Report.select(Report.public(r), [])
    refute JSON.encode!(Report.public(r)) =~ "SECRET"
  end

  test "an incomplete run keeps the prior witness" do
    a = %{status: :violation, witness: %{phase: :completion, event_count: 2}}

    assert %{status: :error, incomplete: true, findings: [^a, _]} =
             Report.challenge(%{}, [a, %{status: :error}])

    assert %{status: :invalid_model} = Report.challenge(%{}, [a, %{status: :invalid_model}])
    assert %{status: :inconclusive} = Report.challenge(%{}, [])
  end
end
