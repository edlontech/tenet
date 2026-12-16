defmodule Tenet do
  @moduledoc """
  Check a chronological event list using `Tenet.Assertions` or replay it
  against a native `Tenet.Contract`.
  """

  @type trace :: [term()]
  @type contract :: module() | Path.t()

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
