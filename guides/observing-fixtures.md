# Observing Fixtures

Use `observe/2` when your test exercises a running system instead of building a list of events. Your application supplies a `Tenet.Adapter` to capture those events. Tenet does not instrument the application or replace `ExUnit.Case`.

## Capture events in order

`MyQueue` stands in for an application with an append-only event log. Each test owns a separate queue. The adapter records its position at attachment and returns only later events.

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

- `attach/1` runs in the test process. Scope capture to the given subject. On a shared event bus, use explicit request or session identity. The test process alone cannot separate requests.
- `drain/1` closes the capture window. Synchronize with the source so all expected events have arrived before returning them in order. Tenet does not wait for events. Project and redact before buffering sensitive data. Only the events you return reach the contract, failure report or Quint.
- `detach/1` releases resources after every successful attachment, even if draining fails. Tenet runs `drain/1` and `detach/1` in separate workers with five seconds each. Keep everything they need in the token.

A capture must contain 1 to 1,000 events. Report overflow rather than dropping events.

## Choose when to finish

Use the `QueueContract` from [Contracts and Replay](contracts-and-replay.md). Call `observe/2` in a test or per-test `setup`, never in `setup_all`.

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

**Finish explicitly** if the adapter needs the source alive. `Tenet.finish!/1` drains, detaches, checks and returns the events. Only the owning test can finish a handle, and only once.

**Let ExUnit finish** if the source outlives the test. Ignoring the handle schedules the same check on exit, and a violation fails the test. By then the test process and children started with `start_supervised!` are gone. Here the queue survives because its `on_exit` callback was registered first and runs last.

The second test leaves a prompt queued and passes. Finishing capture is separate from checking completion: only `complete: true` requires an empty queue.
