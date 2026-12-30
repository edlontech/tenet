# Discovery and Challenge

`Tenet.discover/2` finds rules that held in a sample of event lists or simulated model runs. `Tenet.challenge/3` tests those same rules on independent observations. It can also check an authored Quint contract directly.

Both operations need the [Quint CLI and Rust evaluator](quint-checker.md#requirements), even for Elixir traces. Neither runs your application, writes a specification, saves a scenario or uploads evidence.

## Start with traces

Suppose each attached observer must eventually detach. Counting all attachments and detachments together can hide a leak. Use `identity:` to check the balance separately for each observer:

```elixir
training = [[{:attach, 1}, {:drain, 1}, {:detach, 1}]]

report =
  Tenet.discover(training,
    identity: &elem(&1, 1),
    complete: true,
    assumptions: [:single],
    families: [:conservation, :precedence]
  )

balance = Enum.find(report.supported, &(&1.expression == "count(attach) = count(detach)"))
```

Now deliberately mislabel the last detach in a fresh trace:

```elixir
fresh = [[{:attach, 1}, {:attach, 2}, {:drain, 1}, {:detach, 1}, {:drain, 2}, {:detach, 1}]]

result = Tenet.challenge(report, fresh, only: [balance.key], complete: true, assumptions: [:paired])
# result.status == :contradicted
```

The totals still balance, but observer 1 detached twice and observer 2 never detached. This is an injected fault, not a Tenet defect. When checking a real fixture, keep the original trace intact and change only a copy. Confirm the failure with an independent native assertion on a fresh fixture.

## Choose what to measure

Ordinary lists like `[[:attach, :drain], [:attach, :detach]]` need no schema. Event tags supply counts and “seen” flags. Synchronize, redact and clean up in your fixture. Use safe names and synthetic integer IDs, never secrets, PIDs or user content.

- `identity:` partitions events within a trace and resets the projector for each ID. Omit it for aggregate evidence.
- `initial: %{live: 0}` and `project: fn event, facts -> ... end` together add integer or boolean facts. Keep the same lowercase atom keys and types. A relationship may follow from your projection rather than the system.
- `complete: true` certifies a known ending. Training and challenge each default to a prefix. A prefix cannot establish that an observer will never detach.
- `assumptions:` labels record your statements about the sample. Tenet does not infer them.

## Read the report

A completed search can have counterexamples. Inspect `supported`, `contradicted` and `inconclusive`. Each rule counts one outcome per trace or trace/ID pair, not per trigger. A contradiction takes priority over support. Unresolved requirements or a lack of applicable evidence give an inconclusive result.

By default Tenet searches all five families. Narrow the search with `families:`. A trace that never exercises a rule is **not applicable**:

| Family | When the rule is not applicable |
| --- | --- |
| `:conservation` | None of the counters in a balance moves. |
| `:exclusion` | None of the excluded facts holds. |
| `:implication` | The premises never hold. |
| `:precedence` | The later event never occurs. |
| `:monotonicity` | The number never changes. |

Witness positions start at 1 in the original trace. Initialization and completion are separate phases.

Keep the original report in memory. Challenge selects supported rules by default. `only:` selects specific keys, including contradicted rules. `Tenet.Discovery.Report.public(report)` gives you data for JSON without the private plan needed for a challenge. See [Mix Tasks](mix-tasks.md) to run a named target from CI.

## Start with a model

Save the [immutable bit model](exploration-and-regressions.md#define-the-model) as `test/fixtures/explore.qnt`. It models two clients reading the same bit. First look for a trend in the client IDs, then test that trend on observed reads:

```elixir
path = "test/fixtures/explore.qnt"

walks =
  Tenet.discover(path,
    seed: 7,
    samples: 1,
    steps: 1,
    families: [:monotonicity],
    project: fn state -> %{client: String.to_integer(state["lastClient"]["#bigint"])} end
  )

Tenet.challenge(walks, [[{:read, 2}, {:read, 1}]],
  initial: %{client: 0},
  project: fn {:read, id}, _ -> %{client: id} end
)
```

The client ID increases in the one-step sample. Reading first as client 2 and then as client 1 contradicts that trend. A simulated walk is neither an observation nor an exhaustive proof.

- Each walk includes the initial state, then one tag per step, named after the Quint action as written. Elixir event tags are lowercase, so challenge a camelCase action like `addOne` through projected facts.
- If every step records the same action, such as `step`, the report includes the `generic_step` limitation. Supply `project:` to distinguish states. Use matching fact names and types on actual events. A missing projection is inconclusive; incompatible types are errors.
- Reaching `steps` does not mean the model finished. Supply `terminal?: fn state -> ... end` only with a real terminal predicate.

## Challenge a written contract

The bit checker cares about stable replies, not client order. Pass the model path to check the entire `tenet` function instead of selecting rules with `only:`:

```elixir
Tenet.challenge(path, [[:one, :one], [:zero, :one]])
```

The checker accepts constant ones even though the simulator predicts zero. It reports a **violation** at event 2 of the second trace.

Review a human or agent's `.qnt` draft against the requirements, not only the training data. Check decoding, identity scope, initialization, prefix safety and completion. Typecheck the draft, test legal alternatives, inject a known failure and challenge it on fresh observations. Distinguish search exhaustion and invalid models from violations. To run new inputs and keep a native regression, see [Exploration and Regressions](exploration-and-regressions.md).

## Limits and performance

- Supply 1 to 1,000 traces of 1 to 1,000 events. The search allows 10,000 candidates before filtering.
- Each framed mining request and reply is limited to 65,536 bytes. Tenet pages whole histories and rule blocks. An oversized history fails rather than being truncated.
- Model campaigns require a nonnegative seed and 1 to 1,000 samples and steps each. Outside ExUnit the caller or CI owns cancellation.

With all five families, 3 tags give 44 rules, 6 give 780 and 9 give 7,500. Ten or more exceed the budget and return `candidate_budget`, mostly because of conservation. That report includes `candidates` and `limits.candidates`, so you can see how far to narrow `families:`. Projected numbers also increase the search space.

On an Apple M4 Pro with Quint 0.35.0, each request took about 0.9 seconds to start a Quint process. Quint then checked roughly 4,500 rule and snapshot pairs per second. These measurements illustrate the effect of limiting `families:`:

| Corpus | Families | Time |
| --- | --- | --- |
| 3 tags, 10 traces of 10 events | all | 4 s |
| 6 tags, 20 traces of 30 events | all | 91 s |
| 6 tags, 20 traces of 30 events | `[:precedence]` | 4 s |
| 9 tags, 5 traces of 20 events | all | 346 s |

For larger searches, narrow `families:` and raise `@tag timeout:` above ExUnit's 60-second default.

## Error reports

An error report names a `stage` and a `reason`, never the input itself.

| Reason | What to check |
| --- | --- |
| `invalid_options`, `invalid_corpus`, `invalid_trace` | Options, list structure and size limits. |
| `invalid_event`, `invalid_identity`, `invalid_facts` | Event shape, IDs and projector failures or changes to keys or types. |
| `not_a_file`, `quint_not_found` | The model or contract path and the local Quint installation. |
| `generation_failed`, `invalid_sample` | Whether Quint can sample the model and the projector can read each walk. |
| `candidate_budget`, `too_large`, `batch_failed`, `invalid_frame` | Candidate count, request size and processing of search batches. |
| `unknown_target`, `invalid_target` | [Mix target configuration](mix-tasks.md). |
