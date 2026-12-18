defmodule Tenet.Challenge do
  @moduledoc false
  alias Tenet.Discovery.Projection
  alias Tenet.Discovery.Report
  alias Tenet.Quint

  def contract(path, corpus, opts) do
    Projection.options!(opts, [:complete, :assumptions])
    Projection.validate!(corpus)
    complete = Keyword.get(opts, :complete, false)
    model = Quint.prepare!(path)
    n = length(corpus)

    meta = %{
      source: :elixir_trace,
      subject: :contract,
      scope: :trace,
      assumptions: Enum.map(Keyword.get(opts, :assumptions, []), &to_string/1),
      counts: %{traces: n, events: Enum.sum_by(corpus, &length/1)},
      completion: %{complete: if(complete, do: n, else: 0), prefix: if(complete, do: 0, else: n)},
      limits: %{traces: 1000, events: 1000, bytes: 65_536},
      limitations: [:observed_only]
    }

    findings =
      corpus
      |> Enum.with_index(1)
      |> Enum.map(fn {events, i} ->
        model |> Quint.check(events, complete) |> outcome(i, length(events))
      end)

    Report.challenge(meta, findings)
  rescue
    ArgumentError -> Report.error(:challenge, :prepare, :unavailable)
    _ -> Report.error(:challenge, :input, :invalid_input)
  end

  defp outcome(:ok, i, _), do: %{trace: i, status: :supported}

  defp outcome({:violation, pos, _}, i, n),
    do: %{trace: i, status: :violation, witness: witness(i, pos, n)}

  defp outcome({:error, {:search, {status, pos}}}, i, n),
    do: %{trace: i, status: status, witness: witness(i, pos, n)}

  defp outcome({:error, {stage, _}}, i, _),
    do: %{trace: i, status: :error, stage: stage, reason: :check_failed}

  defp witness(i, pos, _) when pos in [-1, 0], do: %{trace: i, phase: :initial}
  defp witness(i, pos, n) when pos == n + 1, do: %{trace: i, phase: :completion, event_count: n}
  defp witness(i, pos, _), do: %{trace: i, phase: :event, event: pos}
end
