defmodule Tenet.Reproduction do
  @moduledoc false
  alias Tenet.ModelChecking.Report
  alias Tenet.ModelChecking.Trace
  alias Tenet.Quint
  alias Tenet.Replay
  alias Tenet.Scenario

  @options [:commands, :run, :reached?, :contract, :complete, :cycles, :target, :save_to]

  @doc "Runs a model trace on a fresh fixture and reports reachability and contract results separately."
  @spec reproduce(map() | {:itf, Path.t()}, keyword()) :: map()
  def reproduce(source, opts) do
    with {:ok, config} <- prepare(opts),
         {:ok, itf, info} <- evidence(source),
         {:ok, fields} <- describe(info, config),
         {:ok, trace} <- Trace.expand(itf, config[:cycles]) do
      fields = Map.put(fields, :temporal, temporal(trace))
      execute(fields, trace, config)
    else
      {:error, {stage, reason}} -> failed(%{}, stage, reason)
    end
  end

  defp prepare(opts) do
    with true <- Keyword.keyword?(opts),
         {:ok, config} <- Keyword.validate(opts, @options),
         true <- Enum.all?([:commands, :run, :reached?], &is_function(config[&1], 1)),
         true <- Enum.all?(Keyword.take(config, [:target, :save_to]), fn {_, v} -> label?(v) end),
         true <- not Keyword.has_key?(config, :cycles) or config[:cycles] in 1..1000 do
      checker = Replay.prepare!(Keyword.take(config, [:contract, :complete]))
      {:ok, Map.put(Map.new(config), :checker, checker)}
    else
      _ -> {:error, {:options, :invalid_options}}
    end
  catch
    _, _ -> {:error, {:options, :invalid_contract}}
  end

  defp evidence({:itf, path}) when is_binary(path) do
    with {:ok, itf} <- Trace.load(path) do
      info =
        case itf do
          %{"#meta" => %{"tenet" => %{"version" => 1} = meta}} ->
            %{label: query_label(meta["query"]), assumptions: meta["assumptions"]}

          _ ->
            %{}
        end

      {:ok, itf, Map.put(info, :source, :itf)}
    end
  end

  defp evidence(%{kind: kind, status: status, private: data, query: %{label: label}} = report)
       when {kind, status} in [{:verification, :counterexample}, {:witness, :reached}] do
    with {:ok, itf} <- Trace.validate(data) do
      {:ok, itf,
       %{
         source: :report,
         label: label,
         assumptions: report[:assumptions],
         backend: report[:backend],
         scope: report[:scope]
       }}
    end
  end

  defp evidence(report) when is_map(report), do: {:error, {:source, :missing_trace}}
  defp evidence(_), do: {:error, {:source, :invalid_source}}

  defp label?(v),
    do:
      is_binary(v) and String.valid?(v) and String.trim(v) != "" and not String.contains?(v, "\0")

  defp query_label(%{"label" => label}), do: label
  defp query_label(_), do: nil

  defp assumptions(nil), do: {:ok, []}

  defp assumptions(labels) do
    if is_list(labels) and not List.improper?(labels),
      do: {:ok, Enum.filter(labels, &label?/1)},
      else: {:error, {:source, :invalid_assumptions}}
  end

  defp describe(info, config) do
    artifact = if label?(info[:label]), do: info.label
    target = config[:target] || artifact

    with {:ok, assumptions} <- assumptions(info[:assumptions]),
         true <- not is_nil(target) do
      {:ok,
       %{
         source: info.source,
         target: target,
         artifact_target: artifact,
         assumptions: assumptions,
         backend: if(label?(info[:backend]), do: info.backend, else: :unknown),
         scope: if(info[:scope] in [:bounded, :finite_instance], do: info.scope, else: :unknown)
       }}
    else
      false -> {:error, {:options, :missing_target}}
      error -> error
    end
  end

  defp temporal(%{loop_start: nil}), do: nil
  defp temporal(trace), do: %{loop_start: trace.loop_start, requested_cycles: trace.cycles}

  defp execute(fields, trace, config) do
    with {:ok, commands} <- translate(config.commands, trace),
         {:ok, events} <- capture(config.run, commands) do
      result =
        fields
        |> Map.merge(%{command_count: length(commands), event_count: length(events)})
        |> judge(events, config)

      Report.reproduction(Map.put(result, :save, save(config[:save_to], commands, result)))
    else
      {:error, {stage, reason}} -> failed(fields, stage, reason)
    end
  end

  defp translate(fun, trace) do
    case fun.(trace) do
      {:ok, []} ->
        {:error, {:commands, :no_inputs}}

      {:error, :uncontrollable_transition} ->
        {:error, {:commands, :uncontrollable_transition}}

      {:ok, commands} ->
        case Scenario.encode(commands) do
          {:ok, _} -> {:ok, commands}
          {:error, reason} -> {:error, {:commands, reason}}
        end

      _ ->
        {:error, {:commands, :invalid_translation}}
    end
  catch
    _, _ -> {:error, {:commands, :callback_failed}}
  end

  defp capture(run, commands) do
    case run.(commands) do
      events when length(events) in 1..1000 -> {:ok, events}
      _ -> {:error, {:run, :invalid_capture}}
    end
  catch
    _, _ -> {:error, {:run, :callback_failed}}
  end

  defp failed(fields, stage, reason) do
    status =
      if reason in [:missing_trace, :no_inputs, :uncontrollable_transition],
        do: :not_executable,
        else: :error

    Report.reproduction(Map.merge(fields, %{status: status, stage: stage, reason: reason}))
  end

  defp judge(fields, events, %{checker: {checker, complete, _}} = config) do
    scenario = reached(config.reached?, events)
    result = contract(checker, events, complete)
    completion = if complete, do: :complete, else: :prefix

    outcome =
      cond do
        result.contract in [:error, :invalid_model] ->
          %{status: :error, stage: :contract, reason: :checker_failed}

        scenario == :error ->
          %{status: :error, stage: :scenario, reason: :callback_failed}

        true ->
          %{status: :completed}
      end

    fields
    |> Map.merge(result)
    |> Map.merge(outcome)
    |> Map.merge(%{completion: completion, scenario: scenario})
  end

  defp reached(fun, events) do
    case fun.(events) do
      true -> :reached
      false -> :not_reached
      :inconclusive -> :inconclusive
      _ -> :error
    end
  catch
    _, _ -> :error
  end

  defp contract(checker, events, complete) do
    result =
      if is_binary(checker),
        do: Quint.check(checker, events, complete),
        else: Replay.native_result(events, checker, complete)

    outcome(result, complete, length(events))
  catch
    _, _ -> %{contract: :error}
  end

  defp outcome(result, complete, count) do
    case result do
      :ok -> %{contract: if(complete, do: :satisfied, else: :satisfied_so_far)}
      {:violation, rule, phase, index} -> violation(rule, phase, index)
      {:violation, -1, rule} -> violation(rule, :initial, nil)
      {:violation, i, rule} when i > count -> violation(rule, :completion, nil)
      {:violation, i, rule} -> violation(rule, :event, i)
      {:error, {:search, {status, _}}} -> %{contract: status}
      {:error, _} -> %{contract: :error}
    end
  end

  defp violation(rule, phase, index),
    do: %{contract: :violation, rule: rule, phase: phase, position: index}

  defp save(nil, _, _), do: :not_requested

  defp save(path, commands, %{status: :completed, contract: :violation}) do
    case Scenario.save(path, commands) do
      :ok -> :saved
      {:error, reason} -> {:failed, reason}
    end
  end

  defp save(_, _, _), do: :no_artifact
end
