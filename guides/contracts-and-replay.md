# Contracts and Replay

Use a contract when the validity of an event depends on what happened earlier. For example, a queue may start a prompt only if it is the oldest pending prompt. An order assertion for one prompt won't catch a different prompt jumping the queue.

## Define the queue rules

Put this module above your test module or in a compiled test support file. `initial_state/0` and `transition/2` are ordinary Elixir functions. Their return values are the contract state.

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

Within each phase, checks run in declaration order. Give each check a unique, nonempty string literal as its name.

| Check | State it sees |
| --- | --- |
| `precondition` | Before a matching event, so an invalid start fails before the queue changes. |
| `invariant` | At initialization and after every transition. |
| `completion` | After the last event, only when you pass `complete: true`. |

A raised assertion, `false` or `nil` fails a check. An event with no `transition/2` clause is a contract error that names the event, not a violation. So is a check that returns `:error` or an `:error` tuple: fail with an assertion or a boolean instead.

## Replay a trace

```elixir
Tenet.replay!([{:queued, 7}, {:started, 7}], contract: QueueContract, complete: true)
```

This returns `:ok`. Replay checks the supplied events without starting the application, waiting for work or recreating a process schedule.

By default a trace can be a prefix: `[{:queued, 7}]` passes because the prompt could still start later. With `complete: true`, the same trace fails the “queue drained” check at completion after event 1. The enqueue itself was valid.

## Read a failure

Removing the same prompt twice raises `ExUnit.AssertionError`. The report names the contract, phase, event position, rule and declaration site:

```text
QueueContract · precondition at event 3 · only pending prompts can be removed
test/support/queue_contract.ex:9
Assertion with in failed
History: {:queued, 7} → {:removed, 7} → {:removed, 7}
Replay: Tenet.replay!([{:queued, 7}, {:removed, 7}, {:removed, 7}], contract: QueueContract, complete: false)
```

The history shows the failing event and up to four preceding events. Only small traces of lowercase atom tags and integers get a replay line. To keep the example as a test of the contract:

```elixir
defmodule QueueReplayTest do
  use ExUnit.Case, async: true
  import Tenet.Assertions

  test "a prompt cannot be removed twice" do
    events = [{:queued, 7}, {:removed, 7}, {:removed, 7}]

    assert_violation events, contract: QueueContract, rule: "only pending prompts can be removed"
  end
end
```

`assert_violation` passes only if that rule is the first to fail. A passing trace or another rule failing first fails the test. It takes `complete:` as replay does and needs a native contract.

Capture failures, adapter failures and broken contracts raise `RuntimeError` or `ArgumentError`, so they cannot be mistaken for a violation or a pass.

## Make sure each rule runs

A precondition runs only for events that match its pattern. With a typo such as `{:remove, id}` for `{:removed, id}`, the check never runs and every trace passes. Name the preconditions a passing trace must exercise:

```elixir
Tenet.replay!([{:queued, 7}, {:removed, 7}],
  contract: QueueContract,
  exercises: ["only pending prompts can be removed"]
)
```

Replay fails and lists the declaration site of each named precondition that matched no event. `observe/2` takes the same option. A contract is covered when every precondition appears in one `exercises:` list and every rule has one `assert_violation`.

Failure reports redact most of the contract state. To see what `transition/2` computed after each event, call the contract directly:

```elixir
Enum.scan(events, QueueContract.initial_state(), &QueueContract.transition/2)
```

To check the same contract against events from a running test, see [Observing Fixtures](observing-fixtures.md). To use a model instead of an Elixir module, see [Quint Checker](quint-checker.md).
