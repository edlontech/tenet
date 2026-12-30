# Quint Checker

Pass a trusted local `.qnt` path as `contract:` to check events against a Quint model instead of a [native contract](contracts-and-replay.md). The same path works with `Tenet.replay!/2` and `Tenet.observe/2`. `exercises:` and `assert_violation` need a native contract. Tenet resolves relative paths against the current directory when you call.

## Requirements

- On Unix, put the `quint` CLI with its Rust evaluator on `PATH`. Tenet is tested with Quint 0.35.0 and does not check the version.
- The `erlexec` application starts with Tenet. It needs `SHELL` set and refuses to run as root unless configured.
- To keep the default ExUnit suite independent of Quint, tag these tests with `@tag :quint` and use `ExUnit.start(exclude: [:quint])` in `test/test_helper.exs`. Run them with `mix test --only quint`.

## Write a checker

Name the module after the file and export a pure `tenet` function. This example tracks pending IDs for `:queued` and `:removed` events. The import for Tenet's experimental `checkTrace` helper is relative to `specs/queue.qnt` and uses Mix's default `deps/` directory.

```quint
// specs/queue.qnt
module queue {
  import tenet.* from "../deps/tenet/quint/tenet"

  pure def pre(pending: Set[int], e: WireEvent): str =
    if (e._2.length() != 1 or not(Set("queued", "removed").contains(e._1))) "unknown event"
    else if (e._1 == "removed" and not(pending.contains(e._2[0]))) "only pending prompts can be removed"
    else ""

  pure def advance(pending: Set[int], e: WireEvent): Set[int] =
    if (e._1 == "queued") pending.union(Set(e._2[0])) else pending.exclude(Set(e._2[0]))

  pure def drained(pending: Set[int]): str = if (pending == Set()) "" else "queue drained"

  pure def tenet(events: List[(str, List[int])], complete: bool): (int, str) =
    checkTrace(events, complete, Set(), pre, advance, pending => "", drained)
}
```

Run `quint typecheck specs/queue.qnt`, then check a trace in your test:

```elixir
Tenet.replay!([{:queued, 7}, {:removed, 7}], contract: "specs/queue.qnt", complete: true)
```

The queue is empty at completion, so this returns `:ok`. Removing prompt 7 again would violate the precondition at event 3.

## Encode events and return a verdict

Tenet sends each event as a string tag and a list of integers:

| Elixir | Quint |
| --- | --- |
| `{:queued, 7}` | `("queued", [7])` |
| `{:retry, 1, 3}` | `("retry", [1, 3])` |
| `:delta` | `("delta", [])` |

Use lowercase atom tags matching `[a-z][a-z0-9_]*` and integers of magnitude at most 9,007,199,254,740,991. For richer data, project to synthetic IDs or use a native contract.

| Verdict | Meaning |
| --- | --- |
| `(0, "")` | Pass |
| `(-1, rule)` | Invalid initial state |
| `(i, rule)` | First violating event, counting from 1 |
| `(length + 1, rule)` | Failed final check when `complete` is true |
| `(-2 - i, "tenet:inconclusive")` | Search exhausted |
| `(-2 - i, "tenet:invalid_model")` | Invalid model |

For the last two results, `i` is 0 at initialization or the event number. Neither is a violation. Replay raises `RuntimeError` for these results and `ExUnit.AssertionError` for a violation.

## Runtime and errors

Each check starts one `quint repl` process and reads the model from disk. Startup took about 0.3 seconds per check in one measurement. Prefer native contracts for the default suite.

The encoded trace and checker output are limited to 64 KiB each. ExUnit's test timeout bounds the check, which has no deadline of its own. Raise the timeout with `@tag timeout: 120_000` for a slow model. Outside ExUnit the caller or CI owns cancellation.

There is no fallback to a native contract. A missing executable or unusable path raises `ArgumentError` before the adapter attaches. A load error or output other than one verdict raises `RuntimeError`. For a Quint error, Tenet shows the first error block with its code, message and model line. It omits model state and any line that would include your events.
