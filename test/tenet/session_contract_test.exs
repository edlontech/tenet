defmodule Tenet.SessionContractTest do
  use ExUnit.Case, async: true
  use Tenet

  @queue "test/fixtures/queue.qnt"

  defmodule Session do
    @moduledoc "Public turn and queue rules. The Elixir twin of test/fixtures/queue.qnt."
    use Tenet.Contract

    def initial_state, do: %{active: nil, turns: [], pending: [], seen: []}

    def transition({:turn_started, id}, s), do: %{s | active: id, turns: [id | s.turns]}
    def transition({ended, _}, s) when ended in [:finished, :cancelled], do: %{s | active: nil}
    def transition({:queued, id}, s), do: %{s | pending: s.pending ++ [id], seen: [id | s.seen]}
    def transition({:removed, id}, s), do: %{s | pending: List.delete(s.pending, id)}
    def transition({:started, _}, s), do: %{s | pending: tl(s.pending)}
    def transition({:retry, _, _}, s), do: s
    def transition(:delta, s), do: s

    precondition "one turn at a time", {:turn_started, _}, s do
      assert s.active == nil
    end

    precondition "turn ids are not reused", {:turn_started, id}, s do
      assert id not in s.turns
    end

    precondition "only the active turn can end", {ended, id}, s do
      ended not in [:finished, :cancelled] or s.active == id
    end

    precondition "prompt ids are not reused", {:queued, id}, s do
      assert id not in s.seen
    end

    precondition "only pending prompts can be removed", {:removed, id}, s do
      assert id in s.pending
    end

    precondition "start the oldest pending prompt", {:started, id}, s do
      assert [^id | _] = s.pending
    end

    precondition "retry only during a turn", {:retry, _, _}, s do
      assert s.active != nil
    end

    precondition "retry within budget", {:retry, attempt, max}, _ do
      assert attempt in 1..max//1
    end

    precondition "text only during a turn", :delta, s do
      assert s.active != nil
    end

    completion "no active turn", s do
      assert s.active == nil
    end

    completion "queue drained", s do
      assert s.pending == []
    end
  end

  defmodule Origin do
    @moduledoc "Needs the request behind each delta, which the public events do not carry."
    use Tenet.Contract

    def initial_state, do: nil
    def transition({:turn_started, id}, _), do: id
    def transition({ended, _}, _) when ended in [:finished, :cancelled], do: nil
    def transition({:delta, _}, active), do: active

    precondition "text comes from the active request", {:delta, request}, active do
      assert request == active
    end
  end

  defmodule SessionEvents do
    @moduledoc """
    Reads a publication log kept by the source. The `:public` scope reports what
    a subscriber sees. `:origin` keeps the request the source recorded for each
    delta. Neither scope reports text, or an input the session ignored.
    """
    @behaviour Tenet.Adapter

    def attach({_source, scope} = token) when scope in [:public, :origin], do: {:ok, token}

    def drain({source, scope}) do
      {:ok, source |> Agent.get(&Enum.reverse/1) |> Enum.flat_map(&project(&1, scope))}
    end

    def detach(_), do: :ok

    defp project({:text_delta, request, _text}, :origin), do: [{:delta, request}]
    defp project({:text_delta, _request, _text}, :public), do: [:delta]
    defp project({:ignored_input, _request}, _), do: []
    defp project(event, _), do: [event]
  end

  # {projected events, complete, verdict}
  @drains [
    {[{:turn_started, 1}, {:queued, 2}, {:started, 2}, {:finished, 1}], true, :ok},
    {[
       {:turn_started, 1},
       {:queued, 2},
       {:cancelled, 1},
       {:started, 2},
       {:turn_started, 3},
       {:finished, 3}
     ], true, :ok},
    {[{:turn_started, 1}, {:queued, 2}, {:cancelled, 1}], false, :ok},
    {[{:turn_started, 1}, {:queued, 2}, {:cancelled, 1}], true,
     {"completion after event 3", "queue drained"}},
    {[{:turn_started, 1}, {:queued, 2}], true, {"completion after event 2", "no active turn"}}
  ]

  @faults [
    {[{:turn_started, 1}, {:queued, 2}, {:removed, 2}, {:removed, 2}, {:finished, 1}], true,
     {"event 4", "only pending prompts can be removed"}},
    {[{:turn_started, 1}, {:cancelled, 1}, {:retry, 1, 3}], false,
     {"event 3", "retry only during a turn"}},
    {[{:turn_started, 1}, {:cancelled, 1}, {:cancelled, 1}], false,
     {"event 3", "only the active turn can end"}},
    {[{:turn_started, 1}, {:retry, 4, 3}, {:finished, 1}], true,
     {"event 2", "retry within budget"}}
  ]

  @order [
    {[{:turn_started, 1}, {:turn_started, 2}], false, {"event 2", "one turn at a time"}},
    {[{:turn_started, 1}, {:finished, 1}, {:turn_started, 1}], false,
     {"event 3", "turn ids are not reused"}},
    {[{:queued, 2}, {:removed, 2}, {:queued, 2}], false,
     {"event 3", "prompt ids are not reused"}},
    {[{:queued, 2}, {:queued, 3}, {:started, 3}], false,
     {"event 3", "start the oldest pending prompt"}},
    {[{:turn_started, 1}, {:cancelled, 1}, :delta], false, {"event 3", "text only during a turn"}}
  ]

  # One subscriber's view of three different histories.
  @public [{:turn_started, 1}, {:cancelled, 1}, {:turn_started, 2}, :delta, {:finished, 2}]

  test "both valid queue drains" do
    assert_verdicts(@drains, Session)
  end

  test "duplicate publications and late retry" do
    assert_verdicts(@faults, Session)

    # A terminal event does not close capture.
    {drain, true, :ok} = Enum.at(@drains, 1)
    assert capture(drain, :public, contract: Session, complete: true) == drain

    {late, false, _} = Enum.at(@faults, 1)

    error =
      assert_raise ExUnit.AssertionError, fn -> capture(late, :public, contract: Session) end

    assert error.message =~ "precondition at event 3 · retry only during a turn"
  end

  test "turns do not overlap and prompts start in order" do
    assert_verdicts(@order, Session)
  end

  test "same public sequence different origin" do
    history = fn middle ->
      [{:turn_started, 1}, {:cancelled, 1}, {:turn_started, 2}] ++ middle ++ [{:finished, 2}]
    end

    current = history.([{:text_delta, 2, "text"}])
    ignored = history.([{:ignored_input, 1}, {:text_delta, 2, "text"}])
    stale = history.([{:text_delta, 1, "TEXT"}])

    # Without the request, the public contract cannot tell the stale publication apart.
    for raw <- [current, ignored, stale] do
      assert capture(raw, :public, contract: Session, complete: true) == @public
    end

    for raw <- [current, ignored] do
      assert [_, _, _, {:delta, 2}, _] = capture(raw, :origin, contract: Origin)
    end

    error =
      assert_raise ExUnit.AssertionError, fn -> capture(stale, :origin, contract: Origin) end

    assert error.message =~ "precondition at event 4 · text comes from the active request"
    refute error.message =~ "TEXT"
  end

  @tag :quint
  test "Quint agrees with the native contract on shared public events" do
    assert_verdicts(@drains ++ @faults ++ @order ++ [{@public, true, :ok}], @queue)
  end

  defp assert_verdicts(cases, contract) do
    for {events, complete, expected} <- cases do
      assert verdict(events, contract: contract, complete: complete) == expected
    end
  end

  defp verdict(events, opts) do
    Tenet.replay!(events, opts)
  rescue
    error in ExUnit.AssertionError ->
      [line | _] = String.split(error.message, "\n")

      [position, rule] =
        Regex.run(~r/((?:completion after )?event \d+) · (.+)\z/, line, capture: :all_but_first)

      {position, rule}
  end

  defp capture(raw, scope, opts) do
    source = start_supervised!({Agent, fn -> [] end}, id: make_ref())
    watch = observe({source, scope}, [using: SessionEvents] ++ opts)
    Enum.each(raw, fn record -> Agent.update(source, &[record | &1]) end)
    Tenet.finish!(watch)
  end
end
