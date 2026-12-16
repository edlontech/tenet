defmodule Tenet.Quint do
  @moduledoc """
  Checks projected events against a trusted local Quint model.

  A `contract:` given as a path selects this backend. The file's module is
  named after its stem and exports one pure checker:

      pure def tenet(events: List[(str, List[int])], complete: bool): (int, str)

  `{:queued, 7}` arrives as `("queued", [7])` and `:delta` as `("delta", [])`.
  Return `(0, "")` to pass, `(i, rule)` for the first bad event counting
  from 1, `(-1, rule)` for a bad initial state, or `(length + 1, rule)` for a
  failed final check when `complete` is true.

  Each check starts one `quint repl` process on the Rust backend and reads
  the model from disk. See `Tenet.Quint.CLI` for the limits.
  """

  alias Tenet.Quint.CLI
  alias Tenet.Quint.Wire

  @doc "Returns the absolute model path. Raises `ArgumentError` if the model or `quint` is unusable."
  @spec prepare!(Path.t()) :: Path.t()
  def prepare!(path) do
    case CLI.prepare(path) do
      {:ok, absolute} ->
        absolute

      {:error, reason} ->
        raise ArgumentError, "unusable Quint contract #{inspect(path)}: #{inspect(reason)}"
    end
  end

  @doc """
  Checks one trace with one checker process.

  An error is `{stage, cause}` with stage `:encode`, `:run` or `:decode`. It
  means no verdict was obtained, never that the trace passed.
  """
  @spec check(Path.t(), [term()], boolean()) ::
          :ok | {:violation, integer(), String.t()} | {:error, term()}
  def check(path, events, complete) do
    with {:ok, expression} <- stage(:encode, Wire.encode(events, complete)),
         {:ok, output} <- stage(:run, CLI.run(path, expression)) do
      stage(:decode, Wire.decode(output, length(events), complete))
    end
  end

  defp stage(name, {:error, reason}), do: {:error, {name, reason}}
  defp stage(_, result), do: result
end
