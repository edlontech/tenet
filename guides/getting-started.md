# Getting Started

A trace is a list of events in chronological order. If your ExUnit test already has that list, you can check it directly without starting a service or installing Quint.

## Installation

Tenet requires Elixir 1.20 or later in the 1.x series. Add it to `deps/0` in your application's `mix.exs`:

```elixir
{:tenet, "~> 0.1.0", only: :test}
```

Run `mix deps.get` to fetch Tenet from Hex.

## Check a trace

Create `test/queue_test.exs`:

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

Run `mix test test/queue_test.exs`. Both assertions pass. The cancellation concerns a different prompt and doesn't interrupt the order check.

Replace `{:cancelled, 1}` with `{:removed, 7}` and run the test again. The order still holds, but `assert_never` now reports the unexpected removal at event 2.

## Match events

- `assert_order` takes a nonempty literal list of patterns. Each match consumes a distinct event, so repeated expectations need separate events. Gaps are allowed. A failure identifies the first unmet pattern and the last matched position, if any.
- `assert_never` fails at the first matching event anywhere in the list. It passes on an empty list.

Patterns are independent. Pin an existing value with `^`, ignore a field with `_`, or use a partial map to match selected keys. Positions start at 1.

Both assertions evaluate the supplied list once, return `:ok` on success and raise `ExUnit.AssertionError` on mismatch. Neither polls or receives messages.

To check a rule for every prompt, such as starting the oldest pending prompt, use [Contracts and Replay](contracts-and-replay.md). If you need to collect the events first, see [Observing Fixtures](observing-fixtures.md).

## Optional: coding agents

With [Usage Rules](https://usage-rules.hexdocs.pm/readme.html), you can add Tenet's ExUnit rules to `AGENTS.md` and copy the `tenet-verification` skill for discovering properties, checking Quint models and reproducing failures. Merge these options into the list returned by `project/0` in `mix.exs`:

```elixir
[
  usage_rules: [
    file: "AGENTS.md",
    usage_rules: [:tenet],
    skills: [location: ".agents/skills", package_skills: [:tenet]]
  ]
]
```

For the test-only dependency above, make `:usage_rules` and `:igniter` available in `:test` and run `MIX_ENV=test mix usage_rules.sync`. If all three dependencies are available in `:dev`, run `mix usage_rules.sync` instead.
