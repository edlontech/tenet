defmodule Tenet.ModelChecking do
  @moduledoc false
  alias Tenet.ModelChecking.Report
  alias Tenet.ModelChecking.Trace
  alias Tenet.Quint.Verification

  @doc "Checks one invariant or temporal property and reports any counterexample."
  @spec verify(Path.t(), keyword()) :: map()
  def verify(path, opts), do: search(path, opts, :verification, [:invariant, :temporal])

  @doc "Searches for a named observation without checking invariants."
  @spec witness(Path.t(), keyword()) :: map()
  def witness(path, opts), do: search(path, opts, :witness, [:observation])

  defp search(path, opts, kind, selectors) do
    with true <- Keyword.keyword?(opts),
         {[query], rest} <- Keyword.split(opts, selectors),
         {metadata, flags} <- Keyword.split(rest, [:assumptions, :save_to]),
         {:ok, meta} <- Keyword.validate(metadata, assumptions: [], save_to: nil),
         assumptions = meta[:assumptions],
         true <- is_list(assumptions) and not List.improper?(assumptions),
         true <- Enum.all?(assumptions, &label?/1),
         true <- is_nil(meta[:save_to]) or (label?(meta[:save_to]) and is_binary(meta[:save_to])),
         {:ok, hash} <- digest(path),
         {:ok, {result, itf}} <- Verification.run(path, query, flags) do
      fields =
        Map.merge(result, %{
          kind: kind,
          model: Path.basename(path),
          sha256: hash,
          assumptions: Enum.map(assumptions, &to_string/1)
        })

      fields |> report(itf) |> save(meta[:save_to])
    else
      {:error, {stage, reason}} -> Report.model(%{kind: kind, stage: stage, reason: reason}, nil)
      _ -> Report.model(%{kind: kind, stage: :options, reason: :invalid_options}, nil)
    end
  end

  defp label?(v) when is_atom(v), do: not is_nil(v)

  defp label?(v),
    do:
      is_binary(v) and String.valid?(v) and String.trim(v) != "" and not String.contains?(v, "\0")

  # The caller selects the trusted model, never a path from imported metadata.
  # sobelow_skip ["Traversal.FileModule"]
  defp digest(path) do
    if is_binary(path) and String.valid?(path) and File.regular?(path) do
      # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
      {:ok, :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)}
    else
      {:error, {:model, :invalid_path}}
    end
  rescue
    File.Error -> {:error, {:model, :unreadable}}
  end

  defp report(%{status: status} = fields, _) when status not in [:reached, :counterexample],
    do: Report.model(fields, nil)

  defp report(fields, :missing), do: Report.model(fields, nil)

  defp report(fields, {:ok, itf}) do
    case Trace.validate(itf) do
      {:ok, trace} -> Report.model(fields, trace)
      {:error, {:trace, reason}} -> report(fields, {:error, reason})
    end
  end

  defp report(fields, {:error, reason}),
    do: Report.model(Map.merge(fields, %{trace: :invalid, trace_error: reason}), nil)

  defp save(report, nil), do: report

  defp save(%{private: itf} = report, path) do
    meta =
      Map.take(report, [
        :query,
        :status,
        :model,
        :sha256,
        :main,
        :init,
        :step,
        :assumptions,
        :scope,
        :backend,
        :requested_backend,
        :method,
        :max_steps,
        :constraints
      ])

    case Trace.save(path, itf, meta) do
      :ok -> %{report | save: :saved}
      {:error, reason} -> %{report | save: {:failed, reason}}
    end
  end

  defp save(report, _), do: %{report | save: :no_artifact}
end
