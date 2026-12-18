defmodule Tenet.ReplayOutcomeTest do
  use ExUnit.Case, async: true
  alias Tenet.Replay

  defmodule Check do
    use Tenet.Contract

    def initial_state do
      case Process.get(:start, 0) do
        :error -> raise "secret"
        n -> n
      end
    end

    def transition(:tick, n) do
      send(self(), :transition)
      n + 1
    end

    def transition(:crash, _), do: raise("secret")
    def transition(:bad, _), do: :bad
    precondition("allowed", :stop, _, do: nil)
    invariant("valid", n, do: n >= 0)

    invariant "limit", n do
      if n == :bad, do: raise("secret")
      assert n < 2
    end

    completion("finished", n, do: n == 1)
  end

  test "same first failure without parsing messages" do
    assert Replay.native_result([], Check, false) == :ok
    assert Replay.native_result([], Check, true) == {:violation, "finished", :completion, nil}
    assert Replay.native_result([:stop], Check, false) == {:violation, "allowed", :event, 1}
    assert Replay.native_result([:tick, :tick], Check, true) == {:violation, "limit", :event, 2}
    assert_received :transition
    assert_received :transition
    refute_received :transition
    Process.put(:start, -1)
    assert Replay.native_result([:tick], Check, false) == {:violation, "valid", :initial, nil}

    assert_raise ExUnit.AssertionError, ~r/valid/, fn ->
      Replay.check!([:tick], {Check, false})
    end
  end

  test "callback errors are not violations" do
    for event <- [:crash, :unknown, :bad] do
      assert {:error, :callback_failed} = Replay.native_result([event], Check, false)
    end

    Process.put(:start, :error)
    assert {:error, :callback_failed} = Replay.native_result([], Check, false)
  end
end
