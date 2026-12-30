defmodule Tenet.Discovery do
  @moduledoc false
  alias Tenet.Discovery.Pager
  alias Tenet.Discovery.Projection
  alias Tenet.Discovery.Report

  @doc "Projects traces or samples a model, mines the selected families and returns a v1 report."
  @spec discover([Tenet.trace()] | Path.t(), keyword()) :: map()
  def discover(source, opts) do
    true = Keyword.keyword?(opts)
    {families, opts} = Keyword.pop_first(opts, :families, Pager.families())
    true = is_list(families) and families != [] and families -- Pager.families() == []

    with {:ok, {e, plan}} <- project(source, opts),
         {:ok, findings} <- Pager.mine(e, families) do
      Report.discovery(Map.put(e, :families, families), plan, findings)
    else
      # The count tells the caller how far to narrow `families:`.
      {:error, {stage, {:candidate_budget, count}}} ->
        :discovery
        |> Report.error(stage, :candidate_budget)
        |> Map.merge(%{candidates: count, limits: %{candidates: 10_000}})

      {:error, {stage, reason}} ->
        Report.error(:discovery, stage, reason)
    end
  rescue
    _ -> Report.error(:discovery, :options, :invalid_input)
  end

  defp project(source, opts) when is_binary(source), do: Projection.model(source, opts)
  defp project(source, opts), do: Projection.traces(source, opts)
end
