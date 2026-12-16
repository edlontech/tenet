defmodule Tenet do
  @moduledoc """
  Check a chronological event list using `Tenet.Assertions` or replay it
  against a native `Tenet.Contract`.
  """

  @type trace :: [term()]
  @type contract :: module() | Path.t()
  @opaque observation :: reference()

  @doc "Imports `observe/2` and the trace assertions. Keep `use ExUnit.Case` in your test."
  defmacro __using__(_opts) do
    quote do
      import Tenet, only: [observe: 2]
      import Tenet.Assertions, only: [assert_order: 2, assert_never: 2]
    end
  end

  @doc """
  Attaches a `Tenet.Adapter` in a test or per-test `setup`, never `setup_all`.

  Supply `using: Adapter` plus the `contract:` and optional `complete:` options
  from `replay!/2`. The adapter defines the subject: for example, a session
  for a subscription, or `self()` for an isolated execution tree.

      watch = observe(session, using: SessionEvents, contract: SessionContract)
      Session.cancel(session)
      Session.sync(session)
      events = Tenet.finish!(watch)
      assert_never events, :retried

  If the handle is ignored, ExUnit checks the capture on exit. The test and
  its supervised children can be gone by then. Finish explicitly if the
  adapter needs the source alive. `complete: true` never waits for work.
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
  Checks a projected event list against one native `:contract` module.

  Checks invariants at initialization and after each transition. Matching
  preconditions see the state before that transition. Set `complete: true`
  to also require the contract's final checks, even for an empty list.

      Tenet.replay!([{:queued, 7}, {:removed, 7}], contract: QueueContract, complete: true)

  Returns `:ok` or raises `ExUnit.AssertionError` on the first violation.
  Misconfiguration raises `ArgumentError`. An unhandled event or a contract
  execution error raises `RuntimeError`, not a violation. Replay never starts
  the source or waits for events. Supply only data safe to show in a failure.
  """
  @spec replay!(trace(), keyword()) :: :ok
  def replay!(trace, opts) do
    if not is_list(trace) or List.improper?(trace) do
      raise ArgumentError, "expected a proper list of events"
    end

    Tenet.Replay.check!(trace, Tenet.Replay.prepare!(opts))
  end

  @doc """
  Hello world.

  ## Examples

      iex> Tenet.hello()
      :world

  """
  def hello do
    :world
  end
end
