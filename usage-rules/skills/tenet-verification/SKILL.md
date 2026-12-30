---
name: tenet-verification
description: "Use when discovering invariants from Elixir traces, configuring tenet_targets in mix.exs, running Quint through mix tenet.discover or mix tenet.challenge, checking a Quint or Choreo model with Tenet.verify or Tenet.witness, or turning a counterexample into an ExUnit regression with Tenet.reproduce."
---

# Discover and check a property with Tenet

Start with a question that an observation could settle: **Can retrying one job commit it twice?** Identify the job key, what counts as a durable commit, which inputs the test controls and how it knows the run ended. Read the requirements, existing tests and fixture before choosing a rule.

- **Existing implementation, unclear rule:** start with independent sets of observations below.
- **Known property or design only:** go straight to model checking. No application fixture is needed until reproduction.
- **Known inputs and expected behavior:** write a native ExUnit test. No search needed.

Use trusted local models and fixtures. Check `quint --version` (Tenet is tested with 0.35.0). Discovery and challenge need the Rust evaluator even for Elixir traces. Tag Quint tests with `@tag :quint` and run them with `mix test --only quint`. Bound the search and give cold backends enough test timeout.

## Run discovery and challenge from Mix

Look for `:tenet_targets` in the application's `mix.exs`. Read the target module before running it: callbacks execute local code. Reuse an existing target if it captures the right behavior. Otherwise merge these options into the list returned by `project/0`, preserving existing paths and targets:

```elixir
[
  elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
  tenet_targets: %{"jobs" => MyApp.JobEvidence}
]
```

Put this example in `test/support/job_evidence.ex`. It deliberately injects a duplicate commit to check that the challenge catches it:

```elixir
defmodule MyApp.JobEvidence do
  def discover do
    training = [[{:submitted, 1}, {:committed, 1}]]
    {training, [identity: &elem(&1, 1), families: [:conservation], complete: true]}
  end

  def challenge do
    {training, opts} = discover()
    report = Tenet.discover(training, opts)
    duplicate = [[{:submitted, 2}, {:committed, 2}, {:committed, 2}]]
    {report, duplicate, [complete: true]}
  end
end
```

Run from the application root. Replace `jobs` with the configured **string key**, not the module or model path. Put Quint options in the callbacks, not on the command line.

```sh
MIX_ENV=test mix compile
MIX_ENV=test mix tenet.discover jobs --format json
MIX_ENV=test mix tenet.challenge jobs --format json
```

Read stdout and the exit code separately. Expect one JSON object with `version: 1` per task, even on a contradiction. Keep Logger output on stderr. Reject malformed or mixed output. Set a timeout in the calling tool or CI.

| Task and exit | What to do next |
| --- | --- |
| Discovery, 0 | `completed` means the search ran. Inspect `supported`, `contradicted`, `inconclusive` and witnesses. Choose a candidate to challenge. |
| Challenge, 0 | `supported` applies to these observations only. Check which cases actually exercised the rule. |
| Challenge, 1 | Inspect `findings` and the failing `witness`. `contradicted` rejects a hypothesis; `violation` fails an authored checker. Confirm on a fresh fixture before reporting a defect. |
| Either, 2 | Read `status`, `stage` and `reason` when present. For `inconclusive`, seek missing evidence. For `unknown_target` or `invalid_target`, check the key, test compilation and callback return shapes. For `candidate_budget`, compare `candidates` with `limits.candidates` and narrow `families:`. Fix model or tool errors before retrying. |

Expect discovery to support `count(committed) = count(submitted)` at completion. Challenge should exit **1** for job 2. Remove the second commit in the example, recompile and rerun challenge: expect **0**. Neither synthetic run proves anything about the application. If a legal cancellation permits zero commits, equality is too strong. Check **at most one commit per job** instead.

### Replace the control with real evidence

- `discover/0` returns `{source, options}`. Freeze the training data and reserve independent runs for challenge. Use a normal fixture, not `observe/2` outside ExUnit. Return ordered, redacted event lists with lowercase atom tags and synthetic integer IDs. Use `identity:` to separate jobs.
- `challenge/0` returns `{subject, fresh_traces, options}`. Each command runs independently. Rebuild the in-memory report from the same training data, never from discovery JSON. Challenge selects supported rules by default; use `only: [key]` to isolate a rule. Traces default to prefixes. Set `complete: true` separately for each corpus only at known endings.
- For an authored checker, return `{"specs/jobs.qnt", fresh_traces, [complete: true]}` instead. Write the checker against the requirement, not just the training data. Tenet does not generate a spec. Export `pure def tenet(events: List[(str, List[int])], complete: bool): (int, str)`, run `quint typecheck specs/jobs.qnt`, then challenge both a legal alternative and a known violation. See `deps/tenet/guides/quint-checker.md` for verdicts.

To mine simulated walks instead, return `{model_path, [seed: 7, samples: 8, steps: 3]}` from `discover/0`. Match projected model facts to observed events with `initial:` and `project:` on challenge. See `deps/tenet/guides/discovery-and-challenge.md`.

## Check the design and reach the scenario

Model the smallest relevant choices. Keep controllable inputs separate from predicted effects. This model assumes one job and one retry. `step` deduplicates; `faulty` is a deliberate control. Save as `test/fixtures/jobs.qnt` and run `quint typecheck test/fixtures/jobs.qnt`.

```quint
module jobs {
  var input: str
  var commits: int
  action init = all { input' = "", commits' = 0 }
  action submit = all { input == "", input' = "submit", commits' = 1 }
  action retry(dedupe: bool): bool = all {
    input == "submit", input' = "retry",
    commits' = if (dedupe) commits else commits + 1,
  }
  action step = any { submit, retry(true) }
  action faulty = any { submit, retry(false) }
  val atMostOne = commits <= 1
  observation retried = input == "retry"
}
```

From a shell, run one query per call. Read the JSON report and the exit code: 0 for checked or reached, 1 for a counterexample or a target not reached, 2 for no verdict.

```sh
MIX_ENV=test mix compile
MIX_ENV=test mix tenet.verify test/fixtures/jobs.qnt --invariant atMostOne --backend apalache --max-steps 2 --format json
MIX_ENV=test mix tenet.witness test/fixtures/jobs.qnt --observation retried --backend apalache --max-steps 2 --format json
MIX_ENV=test mix tenet.verify test/fixtures/jobs.qnt --invariant atMostOne --step faulty --backend apalache --max-steps 2 --save-to test/fixtures/duplicate.itf.json --format json
```

Expect exits 0, 0 and 1. The last call saves the counterexample for `Tenet.reproduce({:itf, path}, opts)`. To reproduce in the same process, or to pass `assumptions:` or `quint:` options, use the Elixir API in a tagged ExUnit test and keep the original `finding` in memory.

```elixir
model = "test/fixtures/jobs.qnt"
opts = [backend: :apalache, max_steps: 2]
%{status: :checked, scope: :bounded} = Tenet.verify(model, [invariant: "atMostOne"] ++ opts)
%{status: :reached} = Tenet.witness(model, [observation: "retried"] ++ opts)

finding = Tenet.verify(model, [invariant: "atMostOne", step: "faulty"] ++ opts)
%{status: :counterexample, trace: %{kind: :finite}} = finding
```

- Verify one `invariant:` or `temporal:` per call. Encode premises in the model or formula. `assumptions:` only labels them. Search needs `init` and `step`, not a trace checker.
- A witness establishes reachability, not safety. Report `backend`, `method`, `scope` and `max_steps` from the result. Neither `:checked` nor `:not_reached` extends beyond that scope. For `:inconclusive`, `:invalid_model` or `:error`, inspect `stage` and `reason` instead of claiming a pass.
- Report model findings separately from trace availability and `save`. Without an implementation, stop here. Without a usable trace, do not invent commands.

### Distributed protocols with Choreo

Use Choreo when processes have local state and react to messages or timeouts. Its message sets do not preserve FIFO order or duplicate copies. Model those explicitly if the property depends on them. Prefer plain Quint for a single actor.

- Point Tenet at the protocol `.qnt` file, not the library. Pin the imports. Check the property with the requested backend, never silently switch on error.
- If every action is `step`, use `project:` to extract integer or boolean facts from the protocol's namespaced state. Inspect the actual trace for the key. See `deps/tenet/guides/choreo.md` for a two-phase commit example.
- A process pick alone may not identify an input. Record the delivery or timeout the fixture controls in a model variable, especially for named runs without picks. Never turn predicted broadcasts or post-states into fixture commands.

## Reproduce the inputs, not the predicted outcome

Use the original finding or `{:itf, path}` for a saved model trace, not a public summary. Treat imported traces as untrusted data. Cover a native contract as `usage-rules.md` describes: `exercises:` for each precondition and one `assert_violation` per rule. For this example, supply your own `JobsFixture` and native `JobsContract`:

```elixir
translate = fn
  %{states: [%{"input" => ""}, %{"input" => "submit"}, %{"input" => "retry"}]} ->
    {:ok, [["submit", 1], ["retry", 1]]}

  _ ->
    {:error, :uncontrollable_transition}
end

result =
  Tenet.reproduce(finding,
    commands: translate,
    run: &JobsFixture.run/1,
    reached?: &JobsFixture.retried_after_commit?/1,
    contract: JobsContract,
    save_to: "test/fixtures/retry.json"
  )
```

- `commands:` translates the whole bounded trace once. Reject ambiguous inputs. For a cycle, supply `cycles:` and account for the return edge. Finite replay cannot establish unbounded liveness.
- `run:` validates every command before starting a fresh fixture, executes in order, synchronizes, returns actual ordered events and cleans up even on failure. Never drive the application with predicted commits.
- `reached?:` returns `true`, `false` or `:inconclusive`. Check `result.scenario` separately from `result.contract`. Claim reproduction only for `:reached` and `:violation` of the intended `result.rule`. `:completed` alone says neither. A passing prefix is only `:satisfied_so_far`.

## Keep a native regression

With `save_to:`, model search saves an ITF trace. Reproduction saves **commands** only on a completed run with a contract violation. Check `result.save == :saved` and review the file. Use a new path in an existing directory. Never trim commands by a failing event index.

For sampled inputs instead of a specific finding, `Tenet.explore!/1` takes `command:` for **one** non-initial model state, unlike the whole-trace `commands:` above. It can save the same command format on a violation. Pass `test: "name"` in place of `samples:` and `steps:` to drive the fixture with one authored Quint `run`. Those states carry no `mbt::` variables, so translate from model variables.

```elixir
test "retrying a committed job does not commit it twice" do
  events = "test/fixtures/retry.json" |> Tenet.load_commands!() |> JobsFixture.run()
  assert JobsFixture.retried_after_commit?(events) == true
  assert Enum.count(events, &(&1 == {:committed, 1})) == 1
end
```

Run the untagged test with `mix test --exclude quint`. Confirm it fails on the defect and passes after the fix. Report the requirement, assumptions, search bounds, fresh evidence, and what remains untested. Saved inputs do not restore a BEAM schedule.
