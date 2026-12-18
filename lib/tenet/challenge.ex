defmodule Tenet.Challenge do
  @moduledoc false
  alias Tenet.Discovery.Pager
  alias Tenet.Discovery.Projection
  alias Tenet.Discovery.Report
  alias Tenet.Quint

  @doc "Challenges the frozen rules of a discovery report, or a contract path, on fresh traces."
  @spec challenge(map() | Path.t(), [Tenet.trace()], keyword()) :: map()
  def challenge(path, corpus, opts) when is_binary(path), do: contract(path, corpus, opts)

  def challenge(report, corpus, opts) do
    Projection.options!(opts, [:only, :complete, :assumptions, :initial, :project])

    case Report.select(report, opts) do
      {:ok, {plan, rules}} ->
        training = %{
          subject: :candidates,
          training_source: plan.source,
          training_assumptions: report.assumptions
        }

        check(plan, rules, training, corpus, Keyword.delete(opts, :only))

      {:error, {stage, reason}} ->
        Report.error(:challenge, stage, reason)
    end
  rescue
    _ -> Report.error(:challenge, :options, :invalid_input)
  catch
    :throw, {Projection, reason} -> Report.error(:challenge, :options, reason)
  end

  defp check(plan, rules, training, corpus, opts) do
    case Projection.fresh(corpus, plan, opts) do
      {:ok, e} ->
        meta = Map.merge(e, training)

        case Pager.check(e, rules) do
          {:ok, findings} ->
            Report.challenge(meta, findings)

          {:error, {stage, reason}, prior} ->
            Report.challenge(meta, prior) |> Map.merge(Report.error(:challenge, stage, reason))

          {:error, {stage, reason}} ->
            Report.error(:challenge, stage, reason)
        end

      {:error, {:projection, :missing_bridge}} ->
        meta = %{
          schema: plan.schema,
          scope: :trace,
          source: :elixir_trace,
          limitations: [:missing_bridge],
          assumptions: Enum.map(Keyword.get(opts, :assumptions, []), &to_string/1)
        }

        findings = Enum.map(rules, &%{descriptor: &1, status: :inconclusive})
        Report.challenge(Map.merge(meta, training), findings)

      {:error, {stage, reason}} ->
        Report.error(:challenge, stage, reason)
    end
  end

  @doc "Checks every trace against the contract's `tenet` function, one Quint process per trace."
  @spec contract(Path.t(), [Tenet.trace()], keyword()) :: map()
  def contract(path, corpus, opts) do
    Projection.options!(opts, [:complete, :assumptions])
    Projection.validate!(corpus)

    case Projection.prepare(path) do
      {:ok, model} -> Report.challenge(contract_meta(corpus, opts), verdicts(model, corpus, opts))
      {:error, reason} -> Report.error(:challenge, :prepare, reason)
    end
  rescue
    _ -> Report.error(:challenge, :input, :invalid_input)
  catch
    :throw, {Projection, reason} -> Report.error(:challenge, :input, reason)
  end

  defp contract_meta(corpus, opts) do
    complete = Keyword.get(opts, :complete, false)
    n = length(corpus)

    %{
      source: :elixir_trace,
      subject: :contract,
      scope: :trace,
      assumptions: Enum.map(Keyword.get(opts, :assumptions, []), &to_string/1),
      counts: %{traces: n, events: Enum.sum_by(corpus, &length/1)},
      completion: %{complete: if(complete, do: n, else: 0), prefix: if(complete, do: 0, else: n)},
      limits: %{traces: 1000, events: 1000, bytes: 65_536},
      limitations: [:observed_only]
    }
  end

  defp verdicts(model, corpus, opts) do
    complete = Keyword.get(opts, :complete, false)

    corpus
    |> Enum.with_index(1)
    |> Enum.map(fn {events, i} ->
      model |> Quint.check(events, complete) |> outcome(i, length(events))
    end)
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
