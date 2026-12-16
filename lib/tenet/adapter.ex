defmodule Tenet.Adapter do
  @moduledoc """
  Captures one ordered stream per `Tenet.observe/2` registration.

  Scope capture to the given subject or refuse the attachment. Use explicit
  session or request identity on a shared source. An execution-tree adapter
  can use a test PID and uncached `ProcessTree` lookup in isolated fixtures,
  but ancestry identifies emitters, not the owner of a shared request.
  Never fall back from missing subject identity to ancestry.

  Project and redact before buffering. Bound each registration to 1,000
  events at capture time and report overflow instead of dropping entries.
  Never consume the test's messages. Bound adapter-owned waits to 5 seconds
  by default and release workers on timeout. Return safe error reasons.

  `attach/1` runs in the test process. Tenet runs `drain/1` and `detach/1`
  in separate workers with a 5-second deadline each, even after the owner
  exits. Keep cleanup information in the token, not in worker-local state.
  Retain evidence independently or require `Tenet.finish!/1` before source
  shutdown. Neither callback should check business rules.
  """

  @doc "Return only when capture is ready. Roll back partial attachment on failure."
  @callback attach(subject :: term()) :: {:ok, token :: term()} | {:error, term()}

  @doc """
  Close the window and wait for delivery through a known boundary. Return
  projected events in source order. A collector snapshot cannot account for
  outstanding producers. Use a serialization point or verify source positions
  against a known final position. Return `{:error, :ambiguous_order}` or
  `{:error, :source_lost}` rather than guessing. Arrival order is meaningful
  only for a contract about that receiver's observations.
  """
  @callback drain(token :: term()) :: {:ok, Tenet.trace()} | {:error, term()}

  @doc "Release subscriptions and workers, even after an unsuccessful drain."
  @callback detach(token :: term()) :: :ok | {:error, term()}
end
