# Tenet

Check the behavior an ExUnit test already exercises. Assert on a list of events, replay the list against a contract, or attach a contract to a running fixture. Native checks need only Elixir and ExUnit. A Quint model is optional.

With Quint you can also explore generated command sequences and keep a failing one as a native regression. A pass covers only the histories checked, not every possible execution.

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
- There is no fallback to a native contract. A missing executable or unusable model raises `ArgumentError` before the adapter attaches. A load error or any output other than one verdict raises `RuntimeError`. If Quint printed an error, the message shows its first error block: code, message and model line. Model state never appears, and a model line that would include your events is left out.

## Discover hypotheses and challenge them

Discovery asks what held in a sample. Challenge asks whether those **same** properties hold on other observations, or whether the observations satisfy a separately authored contract. Both require the local Quint CLI and Rust backend above, even for Elixir traces. Neither function runs your application, generates a specification, saves a scenario or uploads evidence.

### Start with traces

```elixir
training = [[{:attach, 1}, {:drain, 1}, {:detach, 1}]]
report = Tenet.discover(training,
  identity: &elem(&1, 1), complete: true, assumptions: [:single],
  families: [:conservation, :precedence])

balance = Enum.find(report.supported, &(&1.expression == "count(attach) = count(detach)"))
fresh = [[{:attach, 1}, {:attach, 2}, {:drain, 1}, {:detach, 1}, {:drain, 2}, {:detach, 1}]]
result = Tenet.challenge(report, fresh,
  only: [balance.key], complete: true, assumptions: [:paired])
# result.status == :contradicted. Two detaches for 1, none for 2.
```

The second trace is an injected control, not a Tenet defect. The aggregate counts still balance. In `test/tenet/discovery_integration_test.exs` a probe survives test exit and records both manual and automatic cleanup. Only the held-out copy is relabeled. An independent native assertion catches the same fault on a fresh fixture without Quint.

- Ordinary lists like `[[:attach, :drain], [:attach, :detach]]` need no schema. By default Tenet searches for balances, exclusions, implications, strict precedence and monotone changes. Use `families:` to narrow the search. Counts and “seen” flags come from event tags. Supply `initial: %{live: 0}` and `project: fn event, facts -> ... end` together for extra integer or boolean facts with stable, lowercase atom keys. Projected relationships may follow from your code rather than the system.
- Synchronize, redact and clean up in your fixture. Use safe names and synthetic integer IDs, never secrets, PIDs or user content. `identity:` partitions **within** a trace, resetting the projector per ID. Without it only aggregate evidence is available. `assumptions:` labels are caller statements, not explanations.
- Each rule counts one outcome per trace or trace/ID pair, not per trigger. A trace that never exercises a rule is not applicable: the later event of a precedence never occurs, the premises of an implication never hold, the counters of a balance never move, none of the excluded facts holds, or a number never changes. A contradiction beats support. An unresolved requirement or no applicable evidence is inconclusive. Only certify `complete: true` at a known ending. The default is a prefix, independently for training and challenge. Witness positions are 1-based in the original trace; initialization and completion are separate phases.
- A completed search can have exceptions. Inspect `supported`, `contradicted` and `inconclusive`. Keep the original in-memory report. By default challenge selects supported rules; `only:` can retest an exception by key. JSON from `Tenet.Discovery.Report.public(report)` is data, not an executable plan.

### Start with a model

```elixir
path = "test/fixtures/explore.qnt"
walks = Tenet.discover(path, seed: 7, samples: 1, steps: 1,
  families: [:monotonicity],
  project: fn state -> %{client: String.to_integer(state["lastClient"]["#bigint"])} end)

Tenet.challenge(walks, [[{:read, 2}, {:read, 1}]],
  initial: %{client: 0}, project: fn {:read, id}, _ -> %{client: id} end)
Tenet.challenge(path, [[:one, :one], [:zero, :one]])
```

A walk includes the initial state, then one tag per step, named after the Quint action as written, for example `addOne`. Elixir event tags are lowercase, so a rule about a camelCase action can only be challenged through projected facts. When every step records the same action, such as a generic `step`, the report carries the `generic_step` limitation and you need `project:`. A step budget is not completion; supply `terminal?: fn state -> ... end` only with a real terminal predicate. Model samples are not observations or exhaustive proofs. Bridging projected model facts requires matching names and types on actual events. A missing bridge is inconclusive; incompatible types are errors.

Here client order can contradict a trend sampled in one step. The authored bit checker cares about stable replies instead. It accepts constant ones despite predicting zero and reports a **violation** at event 2 of the second history. A path checks the entire `tenet` function, never `only:`. Rechecking a trace is not rerunning the application.

Review a human or agent's `.qnt` draft against the intended requirements, not only the training data. Check decoding, identity scope, initialization, prefix safety and certified endings. Typecheck the draft, test legal alternatives, inject a known failure and challenge it on fresh observations. Separate search exhaustion or invalid models from violations. Keep a confirmed defect as a native regression that reruns the fixture.

### Run a named target

With the test-only dependency above, configure `tenet_targets: %{"lifecycle" => MyApp.Evidence}` in `project/0` in `mix.exs`. Compile the module in the test environment (for example include `test/support` in `elixirc_paths` for `:test`). A target is trusted local code. Use an ordinary fixture, not `observe/2` outside ExUnit.

```elixir
defmodule MyApp.Evidence do
  def discover, do: {[[:attach, :drain, :detach], [:attach, :drain_failed, :detach]],
                     [families: [:precedence]]}
  def challenge, do: {"test/fixtures/lifecycle.qnt", [[:attach, :drain, :detach, :replay]],
                      [complete: true]}
end
```

The checkout has a compiled test target with this name. Each command stands alone. To challenge candidates instead, return a report built on fixed training data in `challenge/0`, alongside independent histories and options.

```sh
MIX_ENV=test mix compile
MIX_ENV=test mix tenet.discover lifecycle --format json
MIX_ENV=test mix tenet.challenge lifecycle --format json
```

Omit `--format json` for text. For automation precompile, keep callbacks quiet and require exactly one v1 JSON object and newline on stdout. Reject build chatter or malformed output. The task captures what a callback prints, but not Logger output. Send that to stderr in the test environment with `config :logger, :default_handler, config: [type: :standard_error]`. Exit codes: **0** completed discovery (including exceptions) or supported challenge, **1** contradiction or violation, **2** inconclusive, invalid model or operational error.

Limits: 1 to 1,000 traces of 1 to 1,000 events, at most 10,000 candidates before filtering, 65,536 bytes per framed mining request and per reply. Tenet pages whole histories and rule blocks, not partial traces. An oversized history fails rather than being truncated. Model campaigns require a nonnegative seed and 1 to 1,000 samples and steps each. These are bounds, not throughput guarantees. Outside ExUnit the caller or CI owns cancellation.

Speed: each request starts one Quint process, about 0.9 s, and Quint then checks roughly 4,500 rule and snapshot pairs per second (Apple M4 Pro, Quint 0.35.0). The number of candidates grows fast with the number of distinct tags plus projected numbers. All five families give 44 rules for 3 tags, 780 for 6 and 7,500 for 9. Ten or more exceed the budget and return `candidate_budget`, mostly because of conservation.

| Corpus | Families | Time |
| --- | --- | --- |
| 3 tags, 10 traces of 10 events | all | 4 s |
| 6 tags, 20 traces of 30 events | all | 91 s |
| 6 tags, 20 traces of 30 events | `[:precedence]` | 4 s |
| 9 tags, 5 traces of 20 events | all | 346 s |

Pass `families:` for anything beyond a small vocabulary, and raise `@tag timeout:` above ExUnit's 60 s default when a test mines more.

An error report names a `stage` and a `reason`, never the input itself. Input reasons are `invalid_options`, `invalid_corpus` (not a list of 1 to 1,000 lists), `invalid_trace` (not 1 to 1,000 events), `invalid_event`, `invalid_identity` and `invalid_facts` (the projector failed or changed its keys or types). A model or contract path gives `not_a_file`, `quint_not_found` or a similar cause. A model Quint cannot sample gives `generation_failed`, and a walk that cannot be projected gives `invalid_sample`. `candidate_budget`, `too_large`, `batch_failed` and `invalid_frame` come from the search. A Mix target gives `unknown_target` or `invalid_target`.

## From exploration to a native regression

`Tenet.explore!/1` runs new inputs against your application. Unlike `Tenet.replay!/2`, it checks **new observations** every time. Quint chooses the requests. Your fixture decides how to execute them. The checker judges the actual replies, not whether they match the simulator's prediction.

Exclude the optional CLI tests explicitly in `test/test_helper.exs`:

```elixir
ExUnit.start(exclude: [:quint])
```

Suppose two clients can read the same immutable bit. Either value is legal, but it must stay stable. `test/fixtures/explore.qnt` is a small generator and checker for this case. `MyBit` stands for your application, with a synchronous `read/2` returning `:zero` or `:one`.

```elixir
defmodule BitTest do
  use ExUnit.Case

  @model "test/fixtures/explore.qnt"
  @scenario "test/fixtures/stable_reads.json"

  @tag :quint
  test "explore reads" do
    Tenet.explore!(
      model: @model, contract: @model, seed: 7, samples: 8, steps: 3,
      command: &command/1, run: &run/1, save_to: @scenario
    )
  end

  # Add this test only after reviewing and keeping the file.
  test "reads stay stable" do
    events = @scenario |> Tenet.load_commands!() |> run()
    assert Enum.uniq(events) in [[:zero], [:one]]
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

- **Translate** one non-initial ITF (Informal Trace Format) state into one command. Extract only inputs, including any clock deliveries you control. Reject missing choices. Use synthetic IDs, never prompt text, credentials or other sensitive data.
- **Run** the whole list once per sample in the test process. Validate tags, arities and ranges before starting anything. Start fresh, execute in order, synchronize with the application and clean up even on failure. Raise if execution was incomplete. A command may produce several events or none. Return 1 to 1,000 ordered, redacted events for the checker.
- **Keep** the first confirmed violation by supplying `save_to:`. Its parent directory must exist. Tenet never replaces a file. If saving fails, the assertion still reports the rule and save error. Omit the option for no persistent writes. The saved list includes every executed command, even those after the failing **event**. A seed can generate a different walk later. Neither a seed nor a file restores a BEAM schedule.

A v1 file contains only `{"version":1,"commands":[["read",2],["read",1]]}` in this example. The limit is 65,536 bytes and 1 to 1,000 commands, each with a string tag matching `[a-z][a-z0-9_]*` and zero or more integers of magnitude at most 9,007,199,254,740,991. Loading validates the data, not its meaning. The untagged test supplies the fixture and assertion itself and needs no Quint or earlier test run.

Exploration requires trusted local generator and checker paths, a nonnegative integer `seed` and `samples` and `steps` each in `1..1000`. One `quint run` generates the corpus; each history gets its own check. A walk can be shorter than `steps`. Missing walks, invalid ITF or files over 8 MiB fail the run. `complete: false` is the default.

There are four checker outcomes. A pass continues to the next sample. A violation stops with `ExUnit.AssertionError`. A model can also report exhausted search `(-2 - i, "tenet:inconclusive")` or an invalid model `(-2 - i, "tenet:invalid_model")`, where `i` is 0 for initialization or the event number starting at 1. Both stop with `RuntimeError`, distinct from CLI and decoding errors. None of these errors, nor an exception from your fixture, saves a scenario.

## Development

This is a local checkout. Nothing is published.

```sh
mix format --check-formatted
mix test --exclude quint   # needs no Quint
mix test --only quint      # needs Quint 0.35.0 with its Rust evaluator
```
