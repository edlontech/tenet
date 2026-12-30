# Model Checking

Can a retry commit a job twice? Ask the model first. Then run the inputs on a fresh fixture and count its actual commits. A counterexample in the design is not evidence that the implementation made the same mistake.

## Check a design without running Elixir code under test

Put [Quint](https://quint-lang.org/) on `PATH`. These examples use the repository's `test/fixtures/recovery.qnt` with Quint 0.35.0. The model describes one job, a lost acknowledgement, a crash and a retry. The default step remembers durable effects. The `faulty` step trusts a volatile cache. Both can exercise recovery.

```elixir
model = "test/fixtures/recovery.qnt"

%{status: :checked, scope: :bounded} =
  Tenet.verify(model, invariant: "atMostOneEffect", backend: :apalache, max_steps: 4)

%{status: :reached} =
  Tenet.witness(model, observation: "recoveryAfterCommit", backend: :apalache, max_steps: 4)
```

The first call checks safety within four steps. The second checks that the scenario is possible, not that safety holds. From a shell, [`mix tenet.verify` and `mix tenet.witness`](mix-tasks.md#check-a-model) run the same searches. `:not_reached` means a completed search missed its goal within scope. It is not global impossibility. For example, `replayed` in `test/fixtures/lifecycle.qnt` is out of reach at two steps but reachable at six.

Use a trusted `.qnt` file and exactly one named `invariant:` or `temporal:` for `Tenet.verify/2`, or one `observation:` for `Tenet.witness/2`. Temporal and observation searches disable automatic invariants. A search needs an initializer and a step, not a `tenet/2` function. To check **captured events** with a Quint `contract:`, you do need [the pure trace checker](quint-checker.md).

- `main:`, `init:`, `step:`, `backend:` and `max_steps:` are optional. Omit a backend to let Quint choose. Tenet reports `requested_backend: :quint_default` and `backend: :unknown` when the effective choice is unknown. A named backend can be an atom or string. There is no fallback.
- Read `method`, `scope` (`:bounded`, `:finite_instance` or `:unknown`) and `max_steps` separately from `requested_max_steps`. A requested limit is not proof of how much the checker explored. The installed backend decides which modes are supported.
- Use trusted ordered options such as `quint: [{"state-constraints", ["smallQueue"]}]` for a Veil model defining that constraint. Long names have no leading dashes. Scalars use `--name=value`, `true` sends a flag and arrays follow the flag in order. Tenet owns the input, selectors and outputs. It rejects `random-transitions` because sampling cannot establish a verification result. Use absolute paths for backend files: the verifier runs in a private directory.
- `assumptions:` takes atom or string labels, **not** verifier constraints. Encode premises in the formula or model. Adding a label never makes a property hold.
- Cold backends may fetch and compile dependencies. Give the calling ExUnit test a suitable timeout, especially for Veil. Run real checks with `mix test --only quint`; `mix test --exclude quint` runs native controls.

For per-process state, message delivery and timeouts, see [Distributed protocols with Choreo](choreo.md).

## Save the finding, then replay inputs

Run this example in the repository's test environment, in an ExUnit test with `@tag :tmp_dir` and `%{tmp_dir: dir}`. Keep the original report in memory. Publish only its public fields:

```elixir
alias Tenet.ModelChecking.Report
alias Tenet.RecoveryFixture, as: Fixture

itf = Path.join(dir, "duplicate.itf.json")
regression = Path.join(dir, "retry.json")

finding = Tenet.verify("test/fixtures/recovery.qnt",
  invariant: "atMostOneEffect", step: "faulty",
  backend: :apalache, max_steps: 4, save_to: itf)

assert %{status: :counterexample, trace: %{kind: :finite}, save: :saved} = finding
json = JSON.encode!(Report.public(finding))
```

Check the verdict, trace and save independently. `:inconclusive` means an explicitly incomplete search. `:invalid_model` and `:error` are failures, not evidence against the property. Check `stage` and `reason`. A checker without ITF output can still report a counterexample (`trace: :unavailable`). Invalid ITF gives `trace: :invalid` and `trace_error`. Neither is runnable. Results without findings have `trace: :none`.

If `verify/2` or `witness/2` returns `reason: :verifier_failure`, inspect `report.diagnostic` locally for up to 2,048 bytes of Quint's error message. It can contain paths and model details. `Report.public/1` omits it. An unrecognized result stays `:unexpected_result`.

Translate only actions the fixture can control. Here `input` is explicit in the model. Do not copy its predicted commits into the fixture. The single job has ID 1.

```elixir
translate = fn %{states: [_initial | rest]} ->
  inputs = Enum.map(rest, &get_in(&1, ["job", "input"]))

  if inputs == ["submit", "lose_ack", "crash", "retry"] do
    {:ok, [["submit", 1], ["lose_ack", 1], ["crash"], ["retry", 1]]}
  else
    {:error, :uncontrollable_transition}
  end
end

opts = [commands: translate, reached?: &Fixture.recovered_after_commit?/1,
        contract: Fixture.Contract, complete: true]

fault = Tenet.reproduce(finding,
  [run: &Fixture.run(&1, :faulty), save_to: regression] ++ opts)
assert %{status: :completed, scenario: :reached, contract: :violation,
         rule: "at most one effect per job", save: :saved} = fault

clean = Tenet.reproduce({:itf, itf}, [run: &Fixture.run(&1, :clean)] ++ opts)
assert %{source: :itf, scenario: :reached, contract: :satisfied} = clean

commands = Tenet.load_commands!(regression)
assert Enum.count(Fixture.run(commands, :clean), &(&1 == {:committed, 1})) == 1
```

Reproduction never reruns model search. The last assertion can be a native regression with reviewed v1 commands and no Quint installation. Inputs do not restore a BEAM schedule.

## What the two judges know

`commands:` gets the whole bounded trace once: `states`, `vars`, `params`, `meta`, `loop_start` and `cycles`. `run:` gets the complete validated commands once in the caller. Validate every command's meaning **before** starting resources. Use a fresh fixture, synchronize it, return ordered projected events and clean up even on exceptions. Signal failure rather than returning a shortened capture.

Both judges see the same events. `reached?:` returns `true`, `false` or `:inconclusive`. Use `false` only if evidence rules out the target for this run. `contract:` is a native contract module or a trusted Quint checker path. Check `scenario` and the specific failing `rule`: an unrelated violation is a different finding. `position` is a one-based event index, not a command number. Initial and completion failures use `phase` instead.

`status: :completed` means both judges returned, even if a judgment is inconclusive. The default `completion: :prefix` can yield `:satisfied_so_far`. Certify a known ending with `complete: true` for `:satisfied`. For example, attach then failed drain is a legal prefix, but a completed observation must also detach. A failing predicate can leave `scenario: :error` alongside a genuine `contract: :violation`. A checker error or invalid model likewise preserves the scenario result. Overall status is then `:error`. No capture means `:not_run` for both judges. A public summary, missing trace or uncontrollable input is `:not_executable`.

## Loops are return edges

```elixir
retry = Tenet.verify("test/fixtures/handoff.qnt", temporal: "servedFinish",
  step: "step", backend: :veil, assumptions: [:no_permanent_pause])
```

The formula excludes permanent pauses in unfinished phases. It does not force the coordinator to choose the owner. The retry policy can still choose a foreign task repeatedly. The owner-only step passes under this premise. Without it, `eventualFinish` can fail even for the owner.

For a cyclic trace, pass `cycles: 20` to `Tenet.reproduce/2` alongside your callbacks and contract. Omit it for finite traces. For `[Fresh, Ready, Dispatched]`, zero-based `loop: 1` returns to Ready and allows another offer. `loop: 2` stays in Dispatched. Reject that stutter if you cannot control it. Never invent another offer.

Count actual eligible attempts, not states or laps. Twenty offers with every third eligible yield only six attempts. A native prefix can still pass while a Quint deadline checker returns `:inconclusive`. A tenth rejection violates the deadline even if turn eleven succeeds. `temporal.liveness` remains `:inconclusive` for every finite replay. See `test/tenet/temporal_integration_test.exs` for the real handle example.

## Evidence boundaries

Neither save is automatic. Use new paths in existing directories. `save` is `:not_requested`, `:saved`, `:no_artifact` or `{:failed, reason}`. A collision never replaces an existing file or erases a verdict. The public JSON projection converts save failures to objects.

- Search saves the **original**, unexpanded ITF plus `#meta.tenet` v1 provenance. The SHA-256 covers only the entry file, not imports or producer identity. Model data may be sensitive. Use reviewed synthetic values and safe labels.
- Import `{:itf, path}` as untrusted data. Supply a string `target:` if no query label exists. `artifact_target` keeps the original label. Neither labels nor metadata authorize code, flags or verdicts. Validate IDs, tags and state changes in your translator. Reject ambiguous transitions.
- Reproduction saves the full v1 input list only for a completed run with a contract violation. It never saves replies or trims by event index. See [Exploration and Regressions](exploration-and-regressions.md).
- Limits: 8 MiB each for stage and ITF, 64 KiB of diagnostics, 1 to 1,000 laps, at most 10,000 expanded states, 1 to 1,000 commands within 65,536 bytes, and 1 to 1,000 events. The Quint checker wire limits still apply. Excess input is rejected, not truncated.
