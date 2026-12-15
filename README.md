# Tenet

Check an ordered list of events with ordinary Elixir patterns in ExUnit. No observer, running application, Quint or Lean is needed for trace assertions.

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
