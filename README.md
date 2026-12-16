# Tenet

Check the behavior an ExUnit test already exercises. Assert on a list of events, replay the list against a contract, or attach a contract to a running fixture. Native checks need only Elixir and ExUnit. A Quint model is optional.

Tenet checks one recorded history. It does not rerun a schedule, generate inputs or prove a property for every execution. A pass means the supplied events satisfied the contract, nothing more.

## Local installation

For a sibling checkout, add this test dependency to your project's `mix.exs`, then run `mix deps.get`. This example uses a local path, not a published Hex package.

```elixir
{:tenet, path: "../tenet", only: :test}
```

## Trace assertions

```elixir
defmodule QueueTest do
  use ExUnit.Case, async: true
  import Tenet.Assertions

  test "a queued prompt starts without being removed" do
    prompt = 7
    events = [{:queued, 7}, {:cancelled, 1}, {:started, 7}]

    assert_order events, [{:queued, ^prompt}, {:started, ^prompt}]
    assert_never events, {:removed, ^prompt}
  end
end
```

- `assert_order` takes a nonempty literal list of patterns. Unrelated events may appear between matches. Repeated expectations require separate events. A failure identifies the first unmet pattern and the last matched position, if any.
- `assert_never` fails at the first matching event. It passes on an empty list.

Positions start at 1. Both assertions evaluate the supplied list once, return `:ok` on success and raise `ExUnit.AssertionError` on mismatch. They never poll or receive messages. Each pattern is independent: use `^` to match an existing value, `_` to ignore a field, or a partial map to match selected keys.

## Contracts

Use a contract when a rule depends on earlier events. `initial_state/0` and `transition/2` are ordinary functions. Named checks run in the order they are declared.

```elixir
defmodule QueueContract do
  use Tenet.Contract

  def initial_state, do: []
  def transition({:queued, id}, pending), do: pending ++ [id]
  def transition({:removed, id}, pending), do: List.delete(pending, id)
  def transition({:started, _id}, [_ | rest]), do: rest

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
```

- A `precondition` sees the state before a matching event. An `invariant` sees the initial state and every resulting state. A `completion` check runs only when asked.
- A check fails on a raised assertion, `false` or `nil`. An event with no `transition/2` clause is an error in the contract, not a violation.

Replay a list without starting anything:

```elixir
Tenet.replay!([{:queued, 7}, {:started, 7}], contract: QueueContract, complete: true)
```

`complete: true` adds the final checks and never waits for work. `[{:queued, 7}]` passes by default. With `complete: true` it fails as completion after event 1, not as a bad event.

## Observing a fixture

Your application supplies the adapter. Tenet never instruments code by itself and does not replace `ExUnit.Case`. `MyQueue` below stands in for your application: a log that events are appended to.

```elixir
defmodule MyQueue do
  def start, do: Agent.start(fn -> [] end)
  def publish(queue, event), do: Agent.update(queue, &(&1 ++ [event]))
  def position(queue), do: Agent.get(queue, &length/1)
  def events_since(queue, position), do: Agent.get(queue, &Enum.drop(&1, position))
end

defmodule QueueEvents do
  @behaviour Tenet.Adapter

  # Return only once capture is ready.
  def attach(queue), do: {:ok, {queue, MyQueue.position(queue)}}

  # Close the window, wait for your own delivery barrier, return the events in order.
  def drain({queue, position}), do: {:ok, MyQueue.events_since(queue, position)}

  # Called after every successful attach, also when drain fails.
  def detach(_token), do: :ok
end
```

Project and redact in `drain/1`. Only what it returns reaches the contract, a failure report or Quint. `attach/1` runs in the test process. `drain/1` and `detach/1` run in workers of their own with five seconds each, so the token must work outside the test process. Scope capture to the subject you were given: two tests that share an event bus are not separated by their processes alone.

```elixir
defmodule QueueObservationTest do
  use ExUnit.Case, async: true
  use Tenet

  setup do
    {:ok, queue} = MyQueue.start()
    on_exit(fn -> Agent.stop(queue) end)
    %{queue: queue}
  end

  test "finish while the source is alive", %{queue: queue} do
    watch = observe(queue, using: QueueEvents, contract: QueueContract, complete: true)
    MyQueue.publish(queue, {:queued, 7})
    MyQueue.publish(queue, {:removed, 7})

    events = Tenet.finish!(watch)
    assert_never events, {:started, 7}
  end

  test "let ExUnit check on exit", %{queue: queue} do
    observe(queue, using: QueueEvents, contract: QueueContract)
    MyQueue.publish(queue, {:queued, 7})
  end
end
```

- `Tenet.finish!/1` drains, detaches, checks and returns the events. A handle can be finished once, by the test that owns it.
- If you ignore the handle, the same check runs when the test exits and a violation fails that test. The test process and anything started with `start_supervised!` are gone by then. This queue survives because its `on_exit` was registered first and so runs last. Otherwise finish in the test body.
- The second test leaves a prompt queued and passes, because completion is off unless requested.
- Call `observe/2` in a test or per-test `setup`, never in `setup_all`. A capture with no events fails, and so does one with more than 1,000. Synchronize the scenario yourself: Tenet does not wait for events.

## Reading and replaying a failure

A violation names the contract, the phase and event position, the rule and where it was declared:

```text
QueueContract · precondition at event 3 · only pending prompts can be removed
test/support/queue_contract.ex:9
Assertion with in failed
History: {:queued, 7} → {:removed, 7} → {:removed, 7}
Replay: Tenet.replay!([{:queued, 7}, {:removed, 7}, {:removed, 7}], contract: QueueContract, complete: false)
```

The history shows the failing event and up to four before it. The replay line appears only for a small trace of lowercase atom tags and integers. Paste it into a test to keep the case:

```elixir
defmodule QueueReplayTest do
  use ExUnit.Case, async: true

  test "a prompt cannot be removed twice" do
    events = [{:queued, 7}, {:removed, 7}, {:removed, 7}]

    assert_raise ExUnit.AssertionError, ~r/event 3 · only pending prompts can be removed/, fn ->
      Tenet.replay!(events, contract: QueueContract)
    end
  end
end
```

Replay checks the same observations again. It does not start the application or recreate the schedule that produced them. A capture error, an adapter failure or a broken contract raises `RuntimeError` or `ArgumentError`, so it cannot be mistaken for a violation or a pass.

## Optional Quint checker

A `contract:` given as a path selects a Quint model instead of a module. The file's module is named after the file and exports one pure function:

```quint
// specs/queue.qnt
module queue {
  import tenet.* from "../../tenet/quint/tenet"

  pure def pre(pending: Set[int], e: WireEvent): str =
    if (e._1 == "removed" and not(pending.contains(e._2[0]))) "only pending prompts can be removed"
    else ""

  pure def advance(pending: Set[int], e: WireEvent): Set[int] =
    if (e._1 == "queued") pending.union(Set(e._2[0])) else pending.exclude(Set(e._2[0]))

  pure def drained(pending: Set[int]): str = if (pending == Set()) "" else "queue drained"

  pure def tenet(events: List[(str, List[int])], complete: bool): (int, str) =
    checkTrace(events, complete, Set(), pre, advance, pending => "", drained)
}
```

```elixir
Tenet.replay!([{:queued, 7}, {:removed, 7}], contract: "specs/queue.qnt", complete: true)
```

- `{:queued, 7}` arrives as `("queued", [7])`, `{:retry, 1, 3}` as `("retry", [1, 3])` and `:delta` as `("delta", [])`. Tags are lowercase atoms matching `[a-z][a-z0-9_]*`. Values are integers up to 9007199254740991 in magnitude. Anything richer needs a native contract or a projection to ids.
- Return `(0, "")` to pass, `(i, rule)` for the first bad event counting from 1, `(-1, rule)` for a bad initial state, or `(length + 1, rule)` for a failed final check when `complete` is true. `checkTrace` in `quint/tenet.qnt` is an experimental helper that produces these verdicts. The import path is relative to your model.
- The same path works in `observe/2`. A relative path is resolved once, when you call.

Requirements and limits:

- The `quint` CLI with its Rust evaluator must be on `PATH`, on a Unix system. Tenet is tested with Quint 0.35.0 and does not check the version.
- Checks run under the `erlexec` application, which starts with Tenet. It needs `SHELL` set and refuses to run as root unless configured; see the erlexec docs.
- Each check starts one `quint repl` process and reads the model from disk. Startup took about 0.3 seconds per check in one measurement, so prefer native contracts in the default suite.
- The encoded trace and the checker's output are limited to 64 KiB each. A check has no deadline of its own: the test's ExUnit timeout bounds it, so raise it with `@tag timeout:` for a slow model.
- There is no fallback to a native contract. A missing executable or unusable model raises `ArgumentError` before the adapter attaches. A load error or any output other than one verdict raises `RuntimeError`.

## Development

This is a local checkout. Nothing is published.

```sh
mix format --check-formatted
mix test --exclude quint   # needs no Quint
mix test --only quint      # needs Quint 0.35.0 with its Rust evaluator
```
