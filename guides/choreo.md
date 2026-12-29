# Distributed protocols with Choreo

Can one participant commit while another aborts? [Choreo](https://quint.sh/docs/choreo) lets you model each process separately and describe what it does on a message or timeout. Use it when sets of messages capture the behavior you care about. If FIFO order or duplicate deliveries matter, model them explicitly. A set of identical messages cannot distinguish one delivery from two.

## Check two-phase commit

Choreo is a Quint library. Point Tenet at the protocol file, not `choreo.qnt`. For this example, put a trusted checkout of [Choreo](https://github.com/informalsystems/choreo/tree/000cf4eed315187dc6f216a148781cff7dde6521) at `specs/choreo` and keep its relative imports intact. Pin the revision separately: Tenet hashes the entry file, not its imports.

Run this in a test tagged `:quint` or in `MIX_ENV=test iex -S mix`:

```elixir
model = "specs/choreo/examples/two_phase_commit/two_phase_commit.qnt"

%{status: :checked, scope: :finite_instance} =
  Tenet.verify(model, invariant: "consistency", backend: :tlc)
```

The invariant rules out a committed participant and an aborted participant in the same state. It does not require the protocol to finish. With Quint 0.35.1, TLC checked this instance. Apalache and Veil failed to compile it. A backend error gives no verdict on the protocol. See [Model Checking](model-checking.md) for scopes and trace availability.

## Discover facts about messages

In this model every simulated action is called `step`. To distinguish states, project a fact from the global context. Here we count messages across all recipients. A broadcast to three recipients can contribute three entries.

```elixir
project = fn %{"two_phase_commit::choreo::s" => %{"messages" => %{"#map" => inboxes}}} ->
  counts = for [_recipient, %{"#set" => messages}] <- inboxes, do: length(messages)
  %{pending: Enum.sum(counts)}
end

report = Tenet.discover(model,
  seed: 7, samples: 1, steps: 4, families: [:monotonicity], project: project)

{report.limitations, report.supported}
```

Expect `:generic_step` in the limitations. A nondecreasing count on one walk says nothing about whether a real mailbox drains. For [challenge](discovery-and-challenge.md), reconstruct the same fact from independent observations with `initial:` and `project/2`. If you only observe sends, you cannot infer how many messages remain.

## Drive a fixture with inputs

The example's `step` picks a process and then a transition. Knowing that `p3` acted does not tell you whether it prepared or aborted. A predicted `Broadcast` is an effect to observe, not a command to send on the participant's behalf.

- **Sampled walks:** `Tenet.explore!/1` calls `command:` once per non-initial state. In this example `mbt::nondetPicks` contains `v` (the process) and `transition` (the predicted local state and effects). If the fixture controls a delivery or timeout, record that input explicitly in your model and translate it to a command such as `["timeout", 3]`.
- **Named runs:** `test: "commitTest"` replaces `samples:` and `steps:`. The trace contains `two_phase_commit::choreo::s` but no `mbt::` picks. Make the input readable from each state before using [exploration](exploration-and-regressions.md). Supply a separate [Quint checker](quint-checker.md) for `contract:`. The upstream example does not export `tenet/2`.
- **Saved findings:** `Tenet.reproduce/2` gives `commands:` the whole trace. Compare adjacent states if necessary. Return `{:error, :uncontrollable_transition}` if you cannot identify a controllable input. Check what the fresh fixture actually did, independently of the model's prediction.
