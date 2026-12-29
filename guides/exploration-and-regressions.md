# Exploration and Regressions

`Tenet.explore!/1` runs new inputs against your application. Unlike [replay](contracts-and-replay.md), it checks fresh observations every time. Quint chooses the requests. Your fixture executes them. The checker judges the actual replies, not whether they match the simulator's prediction.

## Define the model

Suppose two clients can read the same immutable bit. Either value is legal, but it must stay stable. Save this generator and checker as `test/fixtures/explore.qnt`:

```quint
module explore {
  var lastClient: int
  var prediction: int

  action init = all { lastClient' = 0, prediction' = 0 }
  action step = {
    nondet client = Set(1, 2).oneOf()
    all { lastClient' = client, prediction' = prediction }
  }

  pure def tenet(events: List[(str, List[int])], complete: bool): (int, str) = {
    val result = events.foldl((0, ""), (acc, e) =>
      if (acc._2 != "") acc
      else if (e == events.head() and Set("zero", "one").contains(e._1) and e._2 == [])
        (acc._1 + 1, "")
      else (acc._1 + 1, "stable reads"))
    if (result._2 == "") (0, "") else result
  }
}
```

The generator always predicts zero. The checker accepts either constant reply and reports the first change.

## Run generated commands

Follow the [Quint setup](quint-checker.md#requirements) to keep `:quint` tests out of your default suite. `MyBit` stands for your application, with a synchronous `read/2` returning `:zero` or `:one`.

```elixir
defmodule BitTest do
  use ExUnit.Case

  @model "test/fixtures/explore.qnt"
  @scenario "test/fixtures/stable_reads.json"

  @tag :quint
  test "explore reads" do
    Tenet.explore!(
      model: @model,
      contract: @model,
      seed: 7,
      samples: 8,
      steps: 3,
      command: &command/1,
      run: &run/1,
      save_to: @scenario
    )
  end

  defp command(%{"mbt::nondetPicks" => %{"client" => %{"tag" => "Some", "value" => %{"#bigint" => id}}}}),
    do: ["read", String.to_integer(id)]

  defp run(commands) do
    clients = Enum.map(commands, fn ["read", id] when id in [1, 2] -> id end)
    {:ok, bit} = MyBit.start_link()

    try do
      Enum.map(clients, &MyBit.read(bit, &1))
    after
      MyBit.stop(bit)
    end
  end
end
```

Run `mix test --only quint`. Supply trusted local generator and checker paths, a nonnegative integer `seed` and `samples` and `steps` each in `1..1000`. One `quint run` generates the samples. Each history gets its own check. A walk can be shorter than `steps`. Missing walks, invalid ITF files or files over 8 MiB fail the run. `complete: false` is the default.

## Write the fixture callbacks

- **Translate** one non-initial ITF (Informal Trace Format) state into one command. Extract only inputs, including any clock deliveries you control. Reject missing choices. Use synthetic IDs, never prompt text, credentials or other sensitive data. An unnamed action is recorded as `""` in `mbt::actionTaken`. If the translator fails on one, the error says so: name the action in the model, or translate from picks and variables instead.
- **Run** the whole list once per sample in the test process. Validate tags, arities and ranges before starting anything. Start fresh, execute in order, synchronize with the application and clean up even on failure. Raise if execution was incomplete. A command may produce several events or none. Return 1 to 1,000 ordered, redacted events for the checker.

## Run a named scenario

A Quint `run` is a scenario you wrote yourself. Add an action that takes the client as a parameter, and a run that chains it, inside `module explore`:

```quint
  action read(client: int): bool = all { lastClient' = client, prediction' = prediction }
  run rereadTest = init.then(read(2)).then(read(1)).then(read(1))
```

Pass `test:` in place of `samples:` and `steps:`:

```elixir
@tag :quint
test "client 1 reads twice after client 2" do
  Tenet.explore!(
    model: @model,
    contract: @model,
    seed: 7,
    test: "rereadTest",
    command: fn %{"lastClient" => %{"#bigint" => id}} -> ["read", String.to_integer(id)] end,
    run: &run/1
  )
end
```

One `quint test` produces one trace of at most 1,000 steps, checked and saved like a sample. Its states hold only the model's variables: there is no `mbt::actionTaken` or `mbt::nondetPicks`, so the translator reads variables such as `lastClient`. The seed still decides any `nondet` choice inside the run. A run that returns false, or a name that matches no run, fails generation with `RuntimeError`.

## Save a failing scenario

A pass continues to the next sample. The first violation raises `ExUnit.AssertionError`. With `save_to:`, Tenet also tries to save every executed command, even those after the failing **event**. The parent directory must exist. Tenet never replaces a file. If saving fails, the assertion still reports the rule and save error. Omit `save_to:` for no persistent writes.

An inconclusive search or invalid model raises `RuntimeError`, distinct from CLI and decoding errors. See [checker verdicts](quint-checker.md#encode-events-and-return-a-verdict). None of these errors, nor an exception from your fixture, saves a scenario.

A v1 scenario stores only commands:

```json
{"version":1,"commands":[["read",2],["read",1]]}
```

The limit is 65,536 bytes and 1 to 1,000 commands. Each command has a string tag matching `[a-z][a-z0-9_]*` and zero or more integers of magnitude at most 9,007,199,254,740,991. Loading validates the data, not its meaning. A seed can generate a different walk later. Neither a seed nor a file restores a BEAM schedule.

## Keep a native regression

After reviewing and keeping the file, add this untagged test to `BitTest`:

```elixir
test "reads stay stable" do
  events = @scenario |> Tenet.load_commands!() |> run()
  assert Enum.uniq(events) in [[:zero], [:one]]
end
```

The regression runs the saved inputs against a fresh fixture. It needs neither Quint nor an earlier test run.
