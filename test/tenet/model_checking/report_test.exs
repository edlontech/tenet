defmodule Tenet.ModelChecking.ReportTest do
  use ExUnit.Case, async: true
  alias Tenet.ModelChecking.Report
  @itf %{"states" => [%{"x" => "private payload"}], "loop" => 0, "vars" => ["x"]}

  test "verdict survives trace and save failures" do
    for {kind, status} <- [verification: :counterexample, witness: :reached] do
      fields = %{kind: kind, status: status, save: {:failed, :eexist}}

      for trace <- [:unavailable, :invalid] do
        assert %{status: ^status, trace: ^trace} =
                 Report.model(Map.put(fields, :trace, trace), nil)
      end

      assert %{
               private: @itf,
               trace: %{kind: :cycle, loop_start: 0, state_count: 1},
               status: ^status,
               save: {:failed, :eexist}
             } = Report.model(fields, @itf)
    end

    checked = Report.model(%{kind: :verification, status: :checked}, @itf)
    assert checked.trace == :none
    refute Map.has_key?(checked, :private)
  end

  test "completed is not confirmed" do
    report =
      Report.reproduction(%{
        status: :completed,
        scenario: :not_reached,
        contract: :violation,
        rule: "different",
        temporal: %{loop_start: 1, requested_cycles: 20}
      })

    assert %{
             completion: :prefix,
             scenario: :not_reached,
             contract: :violation,
             rule: "different",
             temporal: %{liveness: :inconclusive}
           } = report

    refute Map.has_key?(report, :confirmed)
  end

  test "public view is safe JSON" do
    report =
      Report.model(
        %{
          kind: :witness,
          status: :reached,
          save: {:failed, :eexist},
          query: %{type: :observation, label: "goal", diagnostic: "private payload"}
        },
        @itf
      )

    public =
      Report.public(Map.merge(report, %{path: "/private payload", run: fn -> raise "called" end}))

    assert public.save == %{status: :failed, reason: :eexist}
    assert public.query == %{type: :observation, label: "goal"}
    refute JSON.encode!(public) =~ "private"
  end
end
