defmodule Tenet.ReplayTest do
  use ExUnit.Case, async: true

  defmodule Count do
    use Tenet.Contract

    def initial_state, do: 0

    def transition(:tick, count) do
      send(self(), {:transition, count})
      count + 1
    end

    invariant "one tick at most", count do
      send(self(), {:invariant, count})
      count <= 1
    end

    precondition "record old count", _, count do
      send(self(), {:precondition, count})
      :skip
    end

    precondition "no reset", :reset, _ do
      nil
    end

    precondition "later failure", :reset, _ do
      false
    end
  end

  defmodule InvalidInitial do
    use Tenet.Contract
    def initial_state, do: nil
    def transition(_, _), do: raise("must not run")
    invariant("initialized", state, do: state)
  end

  defmodule Turns do
    use Tenet.Contract

    def initial_state, do: %{active: nil, pending: []}
    def transition({:start, id}, state), do: %{state | active: id}
    def transition({:queue, id}, state), do: %{state | pending: [id]}
    def transition({:take, _}, state), do: %{state | pending: []}
    def transition({:cancel, _}, state), do: %{state | active: nil}
    def transition({:finish, _}, state), do: %{state | active: nil}

    precondition "no overlap", {:start, _}, state do
      is_nil(state.active)
    end

    precondition "cancel active turn", {:cancel, id}, state do
      state.active == id
    end

    completion "queue drained", state do
      state.pending == []
    end

    completion "no active turn", state do
      is_nil(state.active)
    end
  end

  defmodule Queue do
    use Tenet.Contract

    def initial_state, do: []
    def transition({:queued, id}, pending), do: pending ++ [id]
    def transition({:removed, id}, pending), do: List.delete(pending, id)
    def transition({:started, _}, [_ | rest]), do: rest

    precondition "only pending prompts can be removed", {:removed, id}, pending do
      assert id in pending
    end

    precondition "start the oldest pending prompt", {:started, id}, pending do
      assert [^id | _] = pending
    end

    invariant "at most eight pending prompts", pending do
      assert length(pending) <= 8
    end

    completion "queue drained", pending do
      assert pending == []
    end
  end

  defmodule Broken do
    use Tenet.Contract

    def initial_state, do: nil
    def transition(:ok, state), do: state
    def transition({:helper, value}, _), do: helper(value)
    def transition(:assert, _), do: flunk("transition is not a property")
    defp helper(:ok), do: :ok

    precondition "buggy check", :boom, _ do
      raise ArgumentError, "broken helper"
    end
  end

  defmodule Tagged do
    use Tenet.Contract

    def initial_state, do: nil
    def transition(_, state), do: state
    precondition("tuple", :tuple, _, do: {:error, :not_pending})
    precondition("atom", :atom, _, do: :error)
  end

  defmodule MissingTransition do
    def initial_state, do: nil
    def __tenet_checks__, do: []
  end

  test "invalid inputs fail before initialization" do
    for opts <- [
          [],
          nil,
          %{},
          [:contract],
          [contract: Count, using: :source],
          [contract: Count, unknown: true],
          [contract: Count, contract: Turns],
          [contract: Count, complete: false, complete: false],
          [contract: Count, complete: nil],
          [contract: [Count, Turns]],
          [contract: DoesNotExist],
          [contract: MissingTransition],
          [contract: Map]
        ] do
      assert_raise ArgumentError, fn -> Tenet.replay!([], opts) end
    end

    assert_raise ArgumentError, ~r/Quint/, fn -> Tenet.replay!([], contract: "queue.qnt") end

    for trace <- [1..3, nil, [:tick | :tail]] do
      assert_raise ArgumentError, ~r/list/, fn -> Tenet.replay!(trace, contract: Count) end
    end

    refute_received {:invariant, _}
  end

  test "errors are not violations" do
    error = assert_raise RuntimeError, fn -> Tenet.replay!([:ok, :unknown], contract: Broken) end
    assert error.message =~ "unhandled event 2"
    assert error.message =~ inspect(Broken)

    helper =
      assert_raise RuntimeError, fn -> Tenet.replay!([{:helper, :bad}], contract: Broken) end

    assert helper.message =~ "FunctionClauseError"
    assert helper.message =~ "transition"
    refute helper.message =~ "unhandled"

    assert_raise RuntimeError, ~r/transition.*event 1.*AssertionError/, fn ->
      Tenet.replay!([:assert], contract: Broken)
    end

    assert_raise RuntimeError, ~r/buggy check.*event 1.*ArgumentError/, fn ->
      Tenet.replay!([:boom], contract: Broken)
    end
  end

  test "an unhandled event is named" do
    error =
      assert_raise RuntimeError, fn ->
        Tenet.replay!([:ok, {:unknown, 7}], contract: Broken)
      end

    assert error.message =~ "unhandled event 2 ({:unknown, 7}) in transition/2"
  end

  test "an error return is a contract error, not a pass" do
    for event <- [:tuple, :atom] do
      error = assert_raise RuntimeError, fn -> Tenet.replay!([:ok, event], contract: Tagged) end
      assert error.message =~ "Tagged: precondition #{event} at event 2 returned an error"
      refute error.message =~ "not_pending"
    end
  end

  test "a named precondition must match an event" do
    removal = "only pending prompts can be removed"
    start = "start the oldest pending prompt"

    assert :ok =
             Tenet.replay!([{:queued, 7}, {:removed, 7}], contract: Queue, exercises: [removal])

    error =
      assert_raise ExUnit.AssertionError, fn ->
        Tenet.replay!([{:queued, 7}, {:started, 7}], contract: Queue, exercises: [start, removal])
      end

    assert error.message =~ ~r/Queue · no event matched\n.*replay_test\.exs:\d+ · only pending/
    refute error.message =~ start

    for names <- [removal, [:removal], ["at most eight pending prompts"], ["typo"]] do
      assert_raise ArgumentError, ~r/:exercises/, fn ->
        Tenet.replay!([], contract: Queue, exercises: names)
      end
    end

    assert_raise ArgumentError, ~r/:exercises/, fn ->
      Tenet.replay!([], contract: "test/fixtures/queue.qnt", exercises: [removal])
    end
  end

  test "same trace same failure" do
    trace = [{:queued, 7}, {:removed, 7}, {:removed, 7}, {:started, 1}]

    for _ <- 1..2 do
      error = assert_raise ExUnit.AssertionError, fn -> Tenet.replay!(trace, contract: Queue) end
      assert error.message =~ "precondition at event 3 · only pending prompts can be removed"
      assert error.message =~ "replay_test.exs:"
      assert Exception.message(error) =~ "assert id in pending"
      assert error.message =~ "{:removed, 7}, {:started, 1}]"
    end

    assert_raise ExUnit.AssertionError, ~r/invariant at event 9.*at most eight/, fn ->
      Tenet.replay!(Enum.map(1..9, &{:queued, &1}), contract: Queue)
    end
  end

  test "partial is not complete" do
    partial = [{:start, 1}, {:queue, 7}, {:cancel, 1}]
    duplicate = partial ++ [{:cancel, 1}]
    finished = partial ++ [{:take, 7}, {:start, 2}, {:finish, 2}]

    assert :ok = Tenet.replay!(partial, contract: Turns)

    assert_raise ExUnit.AssertionError, ~r/completion after event 3.*queue drained/, fn ->
      Tenet.replay!(partial, contract: Turns, complete: true)
    end

    for opts <- [[contract: Turns], [contract: Turns, complete: true]] do
      assert :ok = Tenet.replay!([], opts)
      assert :ok = Tenet.replay!(finished, opts)

      assert_raise ExUnit.AssertionError, ~r/precondition at event 4.*cancel active turn/, fn ->
        Tenet.replay!(duplicate, opts)
      end

      assert_raise ExUnit.AssertionError, ~r/precondition at event 2.*no overlap/, fn ->
        Tenet.replay!([{:start, 1}, {:start, 2}], opts)
      end
    end

    assert_raise ArgumentError, ~r/completion/, fn ->
      Tenet.replay!([], contract: Count, complete: true)
    end
  end

  test "first failure wins" do
    assert_raise ExUnit.AssertionError, ~r/initial state.*initialized/, fn ->
      Tenet.replay!([:tick], contract: InvalidInitial)
    end

    assert_raise ExUnit.AssertionError, ~r/precondition at event 2.*no reset/, fn ->
      Tenet.replay!([:tick, :reset, :tick], contract: Count)
    end

    assert_received {:invariant, 0}
    assert_received {:precondition, 0}
    assert_received {:transition, 0}
    assert_received {:invariant, 1}
    assert_received {:precondition, 1}
    refute_received {:transition, _}

    assert_raise ExUnit.AssertionError, ~r/invariant at event 2.*one tick at most/, fn ->
      Tenet.replay!([:tick, :tick, :reset], contract: Count)
    end
  end
end
