# Mix Tasks

Run [Discovery and Challenge](discovery-and-challenge.md) from a shell or CI with a named target, or check a model directly. Discovery and challenge need the [Quint CLI and Rust evaluator](quint-checker.md#requirements). Verification and witness search need the Quint CLI and the backend you select.

## Configure a target in your project

With the [test-only dependency](getting-started.md#installation), add `tenet_targets: %{"lifecycle" => MyApp.Evidence}` to the options returned by `project/0` in `mix.exs`. Compile the module in the test environment, for example by including `test/support` in `elixirc_paths` for `:test`.

A target is trusted local code. Use an ordinary fixture to collect observations, not `observe/2` outside ExUnit. For example, define `MyApp.Evidence` in `test/support/evidence.ex`:

```elixir
defmodule MyApp.Evidence do
  def discover do
    traces = [[:attach, :drain, :detach], [:attach, :drain_failed, :detach]]
    {traces, [families: [:precedence]]}
  end

  def challenge do
    {training, opts} = discover()
    report = Tenet.discover(training, opts)
    fresh = [[:attach, :drain, :detach, :replay], [:attach, :drain_failed, :detach]]
    {report, fresh, [complete: true]}
  end
end
```

`discover/0` returns `{source, options}`. `challenge/0` returns `{subject, corpus, options}`. To challenge an authored model instead of discovered rules, return the path to your `.qnt` file as the subject.

## Run the target

From your application's root, run:

```sh
MIX_ENV=test mix compile
MIX_ENV=test mix tenet.discover lifecycle --format json
MIX_ENV=test mix tenet.challenge lifecycle --format json
```

The example covers both successful and failed drains, so the challenge returns `supported`. Remove the failed drain from `fresh` and the result becomes `inconclusive`: no event exercises the rule “attach before drain_failed”.

Omit `--format json` for text. Each task stands alone. The example builds the report from fixed training data inside `challenge/0` rather than reading the previous command's output.

## Check a model

`mix tenet.verify` and `mix tenet.witness` run [Model Checking](model-checking.md) on a trusted `.qnt` file. They need no target and do not start your application. With the repository's recovery model:

```sh
MIX_ENV=test mix tenet.verify test/fixtures/recovery.qnt --invariant atMostOneEffect --backend apalache --max-steps 4 --format json
MIX_ENV=test mix tenet.witness test/fixtures/recovery.qnt --observation recoveryAfterCommit --backend apalache --max-steps 4 --format json
```

The first reports `checked` and the second `reached`. Add `--step faulty` to the first and it reports a `counterexample` with exit code 1.

Pass the model path and exactly one `--invariant` or `--temporal` to verify, or one `--observation` to witness. `--main`, `--init`, `--step`, `--backend`, `--max-steps` and `--save-to` are the options of `Tenet.verify/2`. For `assumptions:` labels or extra `quint:` flags, call the Elixir API. The output is the public report, without the verifier's diagnostic. `--save-to` keeps the trace so that `Tenet.reproduce({:itf, path}, opts)` can run its inputs later.

## Use the output in automation

Precompile, keep callbacks quiet and require exactly one v1 JSON object followed by a newline on stdout. Reject build chatter or malformed output. The task captures what a callback prints, but not Logger output. Direct Logger to stderr in the test environment with `config :logger, :default_handler, config: [type: :standard_error]`.

| Exit code | Meaning |
| --- | --- |
| `0` | Completed discovery (even with contradicted rules), supported challenge, checked property or reached observation |
| `1` | Contradiction, violation, counterexample or observation not reached by a completed search |
| `2` | Inconclusive, invalid model or operational error |

For `unknown_target` or `invalid_target`, check the configured name, test environment and callback return values. For other causes, see [Error reports](discovery-and-challenge.md#error-reports).
