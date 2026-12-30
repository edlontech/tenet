defmodule Tenet do
  @moduledoc """
  Check a chronological list of events with `Tenet.Assertions`, replay it
  against a `Tenet.Contract`, or observe a running fixture with `observe/2`.
  See [Getting Started](guides/getting-started.md) for a first ExUnit test.

  Use `Tenet.Quint` to check traces against a model. You can also discover
  and challenge hypotheses or run generated commands with `explore!/1`.
  """

  @type command :: nonempty_list(String.t() | integer())
  @type trace :: [term()]
  @type contract :: module() | Path.t()
  @opaque observation :: reference()

  @doc "Checks one named `:invariant` or `:temporal` property of a trusted Quint model."
  @spec verify(Path.t(), keyword()) :: map()
  defdelegate verify(model, opts), to: Tenet.ModelChecking

  @doc "Searches a trusted Quint model for one named `:observation`, without checking invariants."
  @spec witness(Path.t(), keyword()) :: map()
  defdelegate witness(model, opts), to: Tenet.ModelChecking

  @doc """
  Runs one fresh fixture from a finding or `{:itf, path}`. `commands:` translates
  the whole bounded trace to `{:ok, commands}`, `run:` returns ordered events,
  and `reached?:` returns `true`, `false` or `:inconclusive` on those events.
  The independent `contract:` checks a prefix unless `complete: true`.

      Tenet.reproduce(report, commands: &Jobs.translate/1, run: &Jobs.run/1,
        reached?: &Jobs.recovered?/1, contract: Jobs.Contract)
  """
  @spec reproduce(map() | {:itf, Path.t()}, keyword()) :: map()
  defdelegate reproduce(source, opts), to: Tenet.Reproduction

  @doc """
  Mines observations with Quint. Returns a v1 discovery report, not a proof.

  Pass a list of nonempty event lists (prefixes unless `complete: true`).
  `identity: (event -> integer)` groups by synthetic ID within each trace.
  Supply `initial:` and `project: (event, facts -> facts)` together for extra
  boolean or integer facts. For a trusted model path, supply `seed:`, `samples:`
  and `steps:`, optionally `project: (state -> facts)` and `terminal?: (state -> boolean)`.

  `families:` defaults to `[:conservation, :exclusion, :implication, :precedence,
  :monotonicity]`. `assumptions:` labels are supplied by the caller. Keep the
  report in memory for challenges. Use `Tenet.Discovery.Report.public(report)`
  to get a data-only copy for JSON.
  """
  @spec discover([trace()] | Path.t(), keyword()) :: map()
  defdelegate discover(source, opts \\ []), to: Tenet.Discovery

  @doc """
  Checks independent event lists against a discovery report or a trusted Quint contract.

  A report reuses its projection and supported rules. Use `only: [key]` to
  select specific hypotheses, including exceptions. Model facts need a matching
  `initial:` and `project/2` bridge. A path checks the whole authored contract.
  `complete:` defaults to false for the new traces. Supply fresh `assumptions:`
  labels separately. Returns a v1 challenge report without running the application.
  """
  @spec challenge(map() | Path.t(), [trace()], keyword()) :: map()
  defdelegate challenge(subject, corpus, opts \\ []), to: Tenet.Challenge

  @doc """
  Generates and checks command sequences against fresh fixtures with Quint.

  Supply `:model` and `:contract` paths (possibly the same), a nonnegative
  integer `:seed`, and `:samples` and `:steps` in `1..1000`. `:command`
  translates one non-initial ITF state into one command. `:run` receives a
  whole list, runs it in order on a fresh fixture, synchronizes, cleans up and
  returns 1 to 1,000 projected events. Both functions run in the caller.

  `test: "name"` replaces `:samples` and `:steps` with the one trace of that
  Quint `run`. Its states hold only model variables, with no `mbt::` action
  name or picks, so `:command` must read the variables.

  Returns `:ok` only if all histories pass. `:complete` defaults to `false`.
  The first violation raises `ExUnit.AssertionError`. Only then, if `:save_to`
  is supplied, Tenet tries to save all commands without replacing a file.
  Generation, translation, capture and checker errors raise `RuntimeError`;
  exceptions from `:run` propagate unchanged. Invalid options raise `ArgumentError`.
  """
  @spec explore!(keyword()) :: :ok
  defdelegate explore!(opts), to: Tenet.Exploration

  @doc """
  Loads a v1 command file without running a fixture or starting Quint.

  Returns ordered lists such as `["acquire", 2]` and `["tick"]`. Validate
  the tags and arguments for your fixture before executing any commands.
  Raises `File.Error` for unreadable files and `ArgumentError` for invalid data.
  """
  @spec load_commands!(Path.t()) :: [command()]
  defdelegate load_commands!(path), to: Tenet.Scenario

  @doc "Imports `observe/2` and the trace assertions. Keep `use ExUnit.Case` in your test."
  defmacro __using__(_opts) do
    quote do
      import Tenet, only: [observe: 2]
      import Tenet.Assertions, only: [assert_order: 2, assert_never: 2, assert_violation: 2]
    end
  end

  @doc """
  Attaches a `Tenet.Adapter` in a test or per-test `setup`, never `setup_all`.

  Supply `using: Adapter` plus the `contract:` and optional `complete:` and
  `exercises:` options from `replay!/2`. The adapter defines the subject: for
  example, a session for a subscription, or `self()` for an isolated execution tree.

      watch = observe(session, using: SessionEvents, contract: SessionContract)
      Session.cancel(session)
      Session.sync(session)
      events = Tenet.finish!(watch)
      assert_never events, :retried

  If the handle is ignored, ExUnit checks the capture on exit. The test and
  its supervised children can be gone by then. Finish explicitly if the
  adapter needs the source alive. `complete: true` never waits for work.

  A Quint path is resolved and preflighted before the adapter attaches. The
  checker runs after the adapter is released, also on exit.
  """
  @spec observe(term(), keyword()) :: observation()
  defdelegate observe(subject, opts), to: Tenet.Observation

  @doc """
  Closes capture, releases the adapter and checks the chronological trace.

  Returns the projected events on success. Only the owning test may finish
  a handle, once, even if capture or replay fails. Empty live captures fail.
  """
  @spec finish!(observation()) :: trace()
  defdelegate finish!(handle), to: Tenet.Observation

  @doc """
  Checks a projected event list against one `:contract`: a native
  `Tenet.Contract` module or the path of a trusted `.qnt` model.

  Checks invariants at initialization and after each transition. Matching
  preconditions see the state before that transition. Set `complete: true`
  to also require the contract's final checks, even for an empty list.

      Tenet.replay!([{:queued, 7}, {:removed, 7}], contract: QueueContract, complete: true)

  A precondition whose pattern matches no event never runs, so it passes.
  `exercises: [name]` fails the replay unless each named precondition of a
  native contract matches at least one event.

  Returns `:ok` or raises `ExUnit.AssertionError` on the first violation.
  Misconfiguration raises `ArgumentError`. An unhandled event, a check that
  returns `:error` or an `:error` tuple, or a contract execution error raises
  `RuntimeError`, not a violation. Replay never starts the source or waits
  for events. Supply only data safe to show in a failure.

  A path selects `Tenet.Quint`, which needs the `quint` CLI with its Rust
  evaluator. There is no fallback to a native contract. A relative path is
  resolved once against the current directory. An unusable model or a missing
  executable raises `ArgumentError` before anything runs.

      Tenet.replay!([{:queued, 7}], contract: "specs/queue.qnt", complete: true)

  If the checker cannot load, exceeds its limits or prints anything other
  than one verdict, the call raises `RuntimeError` naming the stage. That is
  a backend error: not a violation and never a pass.
  """
  @spec replay!(trace(), keyword()) :: :ok
  def replay!(trace, opts) do
    if not is_list(trace) or List.improper?(trace) do
      raise ArgumentError, "expected a proper list of events"
    end

    Tenet.Replay.check!(trace, Tenet.Replay.prepare!(opts))
  end
end
