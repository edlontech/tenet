# Tenet in ExUnit

Use plain ExUnit for input/output cases. Use Tenet when the order of events matters or earlier events change what's allowed next. A trace is a list in chronological order. Neither assertions nor replay wait for messages.

## Check a trace

Keep `use ExUnit.Case`. For a single example, import the assertions in your test:

```elixir
import Tenet.Assertions

id = 7
events = [{:queued, 7}, {:queued, 8}, {:started, 7}]
assert_order events, [{:queued, ^id}, {:started, ^id}]
assert_never events, {:removed, ^id}
```

- `assert_order` takes a nonempty **literal** list of independent patterns. Each consumes a distinct event, gaps allowed. Pin shared values with `^`. For an exact sequence, assert list equality instead.
- `assert_never` checks the whole list, not just the gap between matches.
- For a rule across many traces, define a module with `use Tenet.Contract`. Return the state directly from `initial_state/0` and `transition(event, state)`. Handle every projected event. A missing clause is a contract error that names the event, not a violation.
- Give checks unique, nonempty string literals. A `precondition` sees the state before a matching event. An `invariant` runs initially and after every transition. Fail a check with an ExUnit assertion, `false` or `nil`. Returning `:error` or an `:error` tuple raises a contract error.
- `Tenet.replay!(events, contract: QueueContract)` checks a prefix. Pass `complete: true` only at a known ending and define a `completion` check in the native contract. Replay returns `:ok` or raises `ExUnit.AssertionError` on the first violation. It never reruns the application.
- A precondition whose pattern matches no event passes without running. For each precondition, keep one passing trace that names it: `Tenet.replay!(events, contract: QueueContract, exercises: ["rule name"])`. `observe/2` takes `exercises:` too.
- For each rule, keep one rejected trace: `assert_violation bad_events, contract: QueueContract, rule: "rule name"`. It passes only if that rule fails first. Add `complete: true` for a `completion` rule.
- Failure reports redact contract state. To see it, run `Enum.scan(events, QueueContract.initial_state(), &QueueContract.transition/2)`.

## Capture a running fixture

- Add `use Tenet` alongside `use ExUnit.Case` to import the assertions and `observe/2`. Call `watch = observe(queue, using: QueueEvents, contract: QueueContract)` before exercising the fixture, in the test or per-test `setup`, never `setup_all`.
- Implement `Tenet.Adapter` in test support. Scope `attach/1` to the subject and redact before buffering. In `drain/1`, synchronize with the source instead of sleeping. Return 1 to 1,000 ordered events or report failure. Release resources in `detach/1` even after a failed drain. Both workers need the attachment token, not test-process state.
- Call `events = Tenet.finish!(watch)` once in the owning test if the source must stay alive. Otherwise ExUnit checks on exit, after supervised children stop. Finishing capture does not imply `complete: true`.

## Discover and challenge rules with Quint

Look up the target name in `mix.exs` under `:tenet_targets`. Use the `tenet-verification` skill to add a target if needed. Run from the project root with Quint and its Rust evaluator installed. Replace `NAME` with the configured key, not a module or `.qnt` path.

```sh
MIX_ENV=test mix compile
MIX_ENV=test mix tenet.discover NAME --format json
MIX_ENV=test mix tenet.challenge NAME --format json
```

- Inspect discovery's `supported`, `contradicted` and `inconclusive` even on exit 0. Challenge runs independently on fresh traces, not on the discovery JSON. Read `status` and `findings` even on nonzero exit. Exit 1 means contradiction or violation; exit 2 is not a verdict on the application. On `candidate_budget`, compare `candidates` with `limits.candidates` and narrow `families:`.
- For model checking, run `MIX_ENV=test mix tenet.verify MODEL.qnt --invariant NAME --format json` or `mix tenet.witness MODEL.qnt --observation NAME --format json`. Exit 0 means checked or reached, 1 a counterexample or a target not reached, 2 no verdict. Add `--save-to PATH` to keep the trace, then try the inputs on a fresh fixture with `Tenet.reproduce({:itf, PATH}, opts)`. A model finding alone is not an application defect.
- Keep Quint optional: tag checks that need it with `@tag :quint` and exclude them by default. Keep regressions in plain ExUnit using reviewed inputs and fresh observations, not the model's predicted replies.
