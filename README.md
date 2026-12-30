# Tenet

Tenet lets you check sequences of events in ExUnit.

Say you're testing a first-in, first-out queue. If you only check that the queue ends up empty, both of these runs pass:

```text
queued 7 → queued 8 → removed 7 → started 8
queued 7 → queued 8 → started 8 → removed 7
```

But in the second run, job 8 jumped the queue. Job 7 was still waiting.

## Why not just use parameterised tests?

ExUnit's `:parameterize` lets you run the same test with different inputs, including whole sequences of events. If a few input and output pairs tell the whole story, that's all you need.

Tenet helps when **what's allowed next depends on what happened earlier**. Instead of spelling out every valid order, you write one rule in an Elixir [contract](guides/contracts-and-replay.md): “Always start the oldest pending job.”

You can use that contract in every parameterised case. Tenet steps through the events, updating the list of pending jobs as it goes. In the second run it reports the first violation at event 3, `{:started, 8}`, and shows the events leading up to it.

## Installation

Add [Tenet](https://hex.pm/packages/tenet) to your test dependencies in `mix.exs` and run `mix deps.get`:

<!-- x-release-please-start-version -->
```elixir
{:tenet, "~> 0.1.0", only: :test}
```
<!-- x-release-please-end -->

## Quick Start

For one specific case, you don't need a contract. Start with a list of events in the order they happened (a *trace*):

```elixir
defmodule QueueTest do
  use ExUnit.Case, async: true
  import Tenet.Assertions

  test "job 8 starts after job 7 is removed" do
    events = [{:queued, 7}, {:queued, 8}, {:removed, 7}, {:started, 8}]

    assert_order events, [{:removed, 7}, {:started, 8}]
    assert_never events, {:started, 7}
  end
end
```

Swap the last two events and `assert_order` fails. It allows gaps, but the order matters. `assert_never` checks the whole trace. Neither assertion waits for messages.

You can [capture events from a running queue](guides/observing-fixtures.md) and check them against the same contract. If a test fails, `Tenet.replay!/2` lets you check the recorded events again without starting the queue.

## Guides

- [Getting Started](guides/getting-started.md): run your first test and match event patterns.
- [Contracts and Replay](guides/contracts-and-replay.md): check stateful rules and reproduce a violation.
- [Observing Fixtures](guides/observing-fixtures.md): capture events and check them before or after test exit.

### Exploring more cases with Quint (optional)

With [Quint](https://quint-lang.org/), you can generate command sequences from a model and run them against your application. A pass covers only the sequences you tried. If one fails, you can keep the commands as a regression test that runs in ExUnit without Quint.

- [Quint Checker](guides/quint-checker.md): check a trace against a `.qnt` model.
- [Model Checking](guides/model-checking.md): verify a design, find a witness and reproduce inputs on a fresh fixture.
- [Discovery and Challenge](guides/discovery-and-challenge.md): find hypotheses and test them on fresh observations.
- [Mix Tasks](guides/mix-tasks.md): run named targets or check a model, and consume JSON reports in CI.
- [Exploration and Regressions](guides/exploration-and-regressions.md): run generated commands and keep a failing case as a native test.

## Development

```sh
mix docs                   # generates doc/index.html
mix format --check-formatted
mix test --exclude quint   # native suite
mix test --only quint      # tested with Quint 0.35.0 and its Rust evaluator
```
