defmodule Tenet.ModelChecking.Report do
  @moduledoc "Version 1 model search and reproduction reports. Export only `public/1`."

  @common %{
    version: 1,
    status: :error,
    stage: nil,
    reason: nil,
    assumptions: [],
    limitations: [],
    save: :not_requested,
    backend: :unknown,
    scope: :unknown
  }
  @model Map.merge(@common, %{
           kind: :verification,
           query: nil,
           model: :unknown,
           sha256: :unknown,
           main: :unknown,
           init: :unknown,
           step: :unknown,
           requested_backend: :quint_default,
           method: :unknown,
           requested_max_steps: :unknown,
           max_steps: :unknown,
           constraints: [],
           trace: :none,
           trace_error: nil
         })
  @reproduction Map.merge(@common, %{
                  kind: :reproduction,
                  source: nil,
                  target: nil,
                  artifact_target: nil,
                  completion: :not_run,
                  scenario: :not_run,
                  contract: :not_run,
                  rule: nil,
                  phase: nil,
                  position: nil,
                  command_count: 0,
                  event_count: 0,
                  temporal: nil
                })

  @doc false
  @spec model(map(), map() | nil) :: map()
  def model(fields, itf) do
    report = Map.merge(@model, Map.take(fields, [:diagnostic | Map.keys(@model)]))

    case {report.kind, report.status} do
      {:verification, :counterexample} -> evidence(report, itf)
      {:witness, :reached} -> evidence(report, itf)
      _ -> %{report | trace: :none}
    end
  end

  defp evidence(%{trace: :invalid} = report, nil), do: report
  defp evidence(report, nil), do: %{report | trace: :unavailable}

  defp evidence(report, itf) do
    index = itf["loop"]

    trace = %{
      kind: if(is_nil(index), do: :finite, else: :cycle),
      loop_start: index,
      state_count: length(itf["states"])
    }

    Map.merge(report, %{trace: trace, private: itf})
  end

  @doc false
  @spec reproduction(map()) :: map()
  def reproduction(fields) do
    defaults =
      if fields.status == :completed,
        do: %{@reproduction | completion: :prefix},
        else: @reproduction

    report = Map.merge(defaults, Map.take(fields, Map.keys(defaults)))

    if report.temporal do
      %{report | temporal: Map.put(report.temporal, :liveness, :inconclusive)}
    else
      report
    end
  end

  @doc "Projects a Tenet report to JSON-ready fields without executable evidence or verifier diagnostics."
  @spec public(map()) :: map()
  def public(report) do
    schema = if report.kind == :reproduction, do: @reproduction, else: @model
    Map.new(Map.take(report, Map.keys(schema)), fn {key, value} -> {key, project(key, value)} end)
  end

  defp project(:save, {:failed, reason}) when is_atom(reason),
    do: %{status: :failed, reason: reason}

  defp project(key, value) when is_map(value) do
    allowed = %{
      query: [:type, :label],
      trace: [:kind, :state_count, :loop_start],
      temporal: [:loop_start, :requested_cycles, :liveness]
    }

    value |> Map.take(Map.get(allowed, key, [])) |> Map.filter(fn {_, v} -> scalar?(v) end)
  end

  defp project(key, list)
       when key in [:assumptions, :limitations, :constraints] and is_list(list),
       do: Enum.filter(list, &scalar?/1)

  defp project(_, value), do: if(scalar?(value), do: value)
  defp scalar?(value), do: is_atom(value) or is_binary(value) or is_integer(value)
end
