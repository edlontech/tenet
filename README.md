# Tenet

Tenet checks sequences of events in ExUnit tests. Assert on a list, replay it against a stateful contract, or capture events from a running fixture.

Native checks run in ExUnit alone. With [Quint](https://quint-lang.org/) you can also check traces against a model, discover candidate rules and explore new inputs. A pass covers only the histories checked.

## Installation

Add [Tenet](https://hex.pm/packages/tenet) to your test dependencies in `mix.exs` and run `mix deps.get`:

```elixir
{:tenet, "~> 0.1.0", only: :test}
```

## Quick Start

```elixir
defmodule QueueTest do
  use ExUnit.Case, async: true
  import Tenet.Assertions

  test "a queued prompt starts without being removed" do
    events = [{:queued, 7}, {:queued, 8}, {:started, 7}]

    assert_order events, [{:queued, 7}, {:started, 7}]
    assert_never events, {:removed, 7}
  end
end
```

`assert_order` allows intervening events. `assert_never` checks the whole list. Neither waits for messages.

## Guides

- [Getting Started](guides/getting-started.md): run your first test and match event patterns.
- [Contracts and Replay](guides/contracts-and-replay.md): check stateful rules and reproduce a violation.
- [Observing Fixtures](guides/observing-fixtures.md): capture events and check them before or after test exit.

With Quint:

- [Quint Checker](guides/quint-checker.md): check a trace against a `.qnt` model.
- [Model Checking](guides/model-checking.md): verify a design, find a witness and reproduce inputs on a fresh fixture.
- [Discovery and Challenge](guides/discovery-and-challenge.md): find hypotheses and test them on fresh observations.
- [Mix Tasks](guides/mix-tasks.md): run named targets and consume JSON reports in CI.
- [Exploration and Regressions](guides/exploration-and-regressions.md): run generated commands and keep a failing case as a native test.

## Development

```sh
mix docs                   # generates doc/index.html
mix format --check-formatted
mix test --exclude quint   # native suite
mix test --only quint      # tested with Quint 0.35.0 and its Rust evaluator
```
