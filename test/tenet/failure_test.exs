defmodule Tenet.FailureTest do
  use ExUnit.Case, async: true

  alias Tenet.Failure

  @failure %{
    contract: QueueContract,
    rule: "only pending prompts can be removed",
    phase: :precondition,
    index: 3,
    trace: [{:queued, 7}, {:removed, 7}, {:removed, 7}],
    complete: false
  }

  test "third event explains a duplicate removal" do
    assertion =
      assert_raise ExUnit.AssertionError, fn ->
        id = 7
        pending = []
        assert id in pending
      end

    message = report(assertion: assertion, location: {"queue.ex", 13})
    assert message =~ "QueueContract"
    assert message =~ "precondition"
    assert message =~ @failure.rule
    assert message =~ "event 3"
    assert message =~ "queue.ex:13"
    assert message =~ "assert id in pending"
    assert message =~ ~r/left:\s+7/
    assert message =~ ~r/right:\s+\[\]/

    assert report(phase: :initial, index: nil) =~ "initial state"
    assert report(phase: :completion, index: nil, complete: true) =~ "completion after event 3"
  end

  test "bounded history includes the failing event" do
    trace = [:before, :a, :b, :c, :d, :failure, :later]

    context = fn fields ->
      [summary | _] = String.split(report([trace: trace] ++ fields), "Replay:")
      summary
    end

    event = context.(index: 6)
    assert event =~ "History: :a → :b → :c → :d → :failure"
    refute event =~ ":before"
    refute event =~ ":later"

    final = context.(phase: :completion, index: nil, complete: true)
    assert final =~ "History: :b → :c → :d → :failure → :later"
    refute final =~ ":a "
    refute context.(phase: :initial, index: nil) =~ ":before"

    state = %{token: "unprojected-secret"}
    assertion = assert_raise ExUnit.AssertionError, fn -> assert state == %{token: "expected"} end
    refute report(assertion: assertion) =~ "unprojected-secret"
  end

  test "replay hints contain only portable data" do
    trace = [:ready, {:retry_2, -9_007_199_254_740_991, 9_007_199_254_740_991}, :later]
    message = report(trace: trace, index: 2, complete: true)

    assert message =~
             "Replay: Tenet.replay!([:ready, {:retry_2, -9007199254740991, 9007199254740991}, :later], contract: QueueContract, complete: true)"

    assert report(contract: "dir with spaces/queue.qnt") =~
             ~s|Tenet.replay!([{:queued, 7}, {:removed, 7}, {:removed, 7}], contract: "dir with spaces/queue.qnt", complete: false)|

    for bad <- [
          self(),
          %{},
          "text",
          :Upper,
          :"ok\n",
          {:queued},
          {:queued, :id},
          {:queued, 9_007_199_254_740_992},
          {:queued, -9_007_199_254_740_992}
        ] do
      result = report(trace: [:a, :b, :c, bad])
      assert result =~ "original fixture"
      refute result =~ "Tenet.replay!"
    end

    small = report(trace: List.duplicate(:a, 400))
    assert small =~ "Tenet.replay!"
    assert length(String.split(small, ":a,")) == 400
    assert report(trace: List.duplicate(:a, 512)) =~ "original fixture"
  end

  test "event numbers are not command numbers" do
    for {save, expected} <- [
          {:disabled, "not requested"},
          {{:saved, "regression.json"}, "Commands saved to"},
          {{:failed, :eexist}, "not saved: :eexist"},
          {{:failed, {:unknown, "SECRET"}}, "not saved"}
        ] do
      context = %{seed: 9, sample: 0, command_count: 16, save: save}

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Tenet.Replay.finish_quint!(
            "q.qnt",
            @failure.trace,
            false,
            {:violation, 2, "bad removal"},
            context
          )
        end

      assert error.message =~ "event 2 · bad removal"
      assert error.message =~ "seed 9 · sample 0 · 16 commands"
      assert error.message =~ expected
      assert error.message =~ "Replay: Tenet.replay!"
      refute error.message =~ "SECRET"

      if match?({:saved, _}, save),
        do: assert(error.message =~ "regression.json"),
        else: refute(error.message =~ "Commands saved to")
    end
  end

  defp report(fields) do
    error =
      assert_raise ExUnit.AssertionError, fn ->
        Failure.raise_assertion!(Enum.into(fields, @failure))
      end

    Exception.message(error)
  end
end
