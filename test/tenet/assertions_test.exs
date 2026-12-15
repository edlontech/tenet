defmodule Tenet.AssertionsTest do
  use ExUnit.Case, async: true

  import Tenet.Assertions

  test "matches pinned values and partial maps" do
    id = 7

    trace = fn ->
      send(self(), :read)
      [%{kind: :queued, id: id, extra: true}, {:started, 8}, :noise, {:started, id}]
    end

    assert :ok = assert_order(trace.(), [%{kind: :queued, id: ^id}, {:started, ^id}])
    assert_received :read
    refute_received :read

    send(self(), {:removed, id})
    assert :ok = assert_never(trace.(), {:removed, ^id})
    assert_received {:removed, ^id}
    assert_received :read
    refute_received :read
  end

  test "one event cannot match twice" do
    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_order([:noise, {:queued, 7}, :other], [{:queued, _}, {:queued, 7}, :later])
      end

    assert error.message =~ "{:queued, 7}"
    assert error.message =~ "last match at event 2"
    assert :ok = assert_order([:queued, :queued], [:queued, :queued])
  end

  test "order reports when nothing matched, including an empty trace" do
    id = 7

    for events <- [[], [{:queued, 8}]] do
      error = assert_raise ExUnit.AssertionError, fn -> assert_order(events, [{:queued, ^id}]) end
      assert error.message =~ "{:queued, ^id}"
      assert error.message =~ "nothing matched"
    end
  end

  test "each pattern has independent bindings" do
    id = :outside
    events = [{:queued, 3}, {:started, 4}]

    assert_order(events, [{:queued, id} when id == 3, {:started, id} when id == 4])
    assert id == :outside
  end

  test "order requires a nonempty literal pattern list at compile time" do
    for patterns <- [quote(do: []), quote(do: patterns)] do
      assert_raise ArgumentError, ~r/nonempty literal list/, fn ->
        Code.compile_quoted(
          quote do
            import Tenet.Assertions
            assert_order([:ready], unquote(patterns))
          end
        )
      end
    end
  end

  test "rejects non-list traces instead of enumerating them" do
    assert_raise ArgumentError, ~r/list of events/, fn -> assert_never(1..3, 5) end
    assert_raise ArgumentError, ~r/list of events/, fn -> assert_order(1..3, [1, 2]) end
  end

  test "first forbidden event" do
    events = [:ready, {:removed, 7}, {:removed, 8}]

    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_never(events, {:removed, _})
      end

    assert error.message =~ "{:removed, _}"
    assert error.message =~ "event 2"
    assert :ok = assert_never([], _)
  end
end
