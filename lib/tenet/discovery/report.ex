defmodule Tenet.Discovery.Report do
  @moduledoc false
  @priority [:error, :invalid_model, :violation, :contradicted, :inconclusive, :supported]
  @metadata [
    :source,
    :scope,
    :assumptions,
    :limits,
    :limitations,
    :campaign,
    :families,
    :training_assumptions,
    :training_source,
    :subject,
    :counts,
    :completion,
    :stage,
    :reason
  ]

  @doc "Builds the v1 discovery report. The plan and descriptors stay in a closure for `select/2`."
  @spec discovery(map(), map(), [map()]) :: map()
  def discovery(e, plan, findings) do
    named = Enum.map(findings, &name(&1, e))
    groups = Enum.group_by(named, & &1.status)

    rules =
      Enum.zip_with(named, findings, fn item, f -> {item.key, item.status, f.descriptor} end)

    e
    |> metadata()
    |> Map.merge(%{
      version: 1,
      kind: :discovery,
      status: :completed,
      supported: Map.get(groups, :supported, []),
      contradicted: Map.get(groups, :contradicted, []),
      inconclusive: Map.get(groups, :inconclusive, []),
      private: fn -> {plan, rules} end
    })
  end

  @doc "Builds the v1 challenge report. Its status is the most severe finding status."
  @spec challenge(map(), [map()]) :: map()
  def challenge(e, findings) do
    items = Enum.map(findings, &name(&1, e))
    statuses = MapSet.new(items, & &1.status)
    status = Enum.find(@priority, :inconclusive, &MapSet.member?(statuses, &1))

    e
    |> metadata()
    |> Map.merge(%{
      version: 1,
      kind: :challenge,
      status: status,
      incomplete: status in [:error, :invalid_model],
      findings: items
    })
  end

  @doc "Builds a v1 error report from a stage and a payload-free reason."
  @spec error(atom(), atom(), atom()) :: map()
  def error(kind, stage, reason),
    do: %{version: 1, kind: kind, status: :error, stage: stage, reason: reason, incomplete: true}

  @doc "The data-only view for JSON. Drops the private plan."
  @spec public(map()) :: map()
  def public(report), do: Map.delete(report, :private)

  @doc """
  Returns the frozen plan and the descriptors to challenge.

  Supported rules by default, or exactly the `only:` keys. Only an in-memory
  discovery report can be selected, never its JSON view.
  """
  @spec select(term(), keyword()) :: {:ok, {map(), [map()]}} | {:error, {:selection, atom()}}
  def select(%{version: 1, kind: :discovery, status: :completed, private: private}, opts)
      when is_function(private, 0) do
    {plan, rules} = private.()
    defaults = for {key, :supported, _} <- rules, do: key
    keys = Keyword.get(opts, :only, defaults)
    true = is_list(keys) and Enum.uniq(keys) == keys
    set = MapSet.new(keys)
    selected = for {key, _, descriptor} <- rules, key in set, do: descriptor
    true = length(selected) == length(keys)
    {:ok, {plan, selected}}
  rescue
    _ -> {:error, {:selection, :invalid_keys}}
  end

  def select(_, _), do: {:error, {:selection, :not_executable}}

  defp metadata(%{groups: groups, positions: positions} = e) do
    steps = Enum.sum_by(groups, &length(&1.events))
    traces = groups |> MapSet.new(&positions[{&1.key, 0}].trace) |> MapSet.size()

    counts = %{
      groups: length(groups),
      traces: traces,
      events: steps,
      states: steps + length(groups)
    }

    complete = Enum.count(groups, & &1.complete)

    e
    |> Map.take(@metadata)
    |> Map.merge(%{
      counts: counts,
      completion: %{complete: complete, prefix: length(groups) - complete}
    })
  end

  defp metadata(e), do: Map.take(e, @metadata)

  defp name(%{descriptor: d} = f, e) do
    expr = expression(d, e.schema)
    key = Enum.join([e.scope, d.family, d.timing, expr], ":")

    f
    |> Map.take([:status, :counts, :witness])
    |> safe_witness()
    |> Map.merge(%{
      key: key,
      expression: expr,
      scope: e.scope,
      family: d.family,
      timing: d.timing
    })
  end

  defp name(f, _),
    do: safe_witness(Map.take(f, [:status, :trace, :stage, :reason, :witness, :key]))

  defp safe_witness(%{witness: w} = f) when is_map(w),
    do: %{f | witness: Map.take(w, [:trace, :phase, :id, :event, :event_count])}

  defp safe_witness(f), do: f

  defp expression(%{family: :precedence, left: [a], right: [b]}, s),
    do: "#{Enum.at(s.tags, a)} before #{Enum.at(s.tags, b)}"

  defp expression(d, s) do
    cols =
      Enum.map(s.tags, &"count(#{&1})") ++
        Enum.map(s.numbers, &"fact(#{&1})") ++
        Enum.map(s.tags, &"seen(#{&1})") ++ Enum.map(s.flags, &"fact(#{&1})")

    join = fn ids, sep -> Enum.map_join(ids, sep, &Enum.at(cols, &1)) end

    case d.family do
      :conservation ->
        join.(d.left, " + ") <> " = " <> join.(d.right, " + ")

      :exclusion ->
        "not (" <> join.(d.left, " and ") <> ")"

      :implication ->
        join.(d.left, " and ") <> " implies " <> join.(d.right, "")

      :monotonicity ->
        join.(d.left, "") <> if d.right == [1], do: " nondecreasing", else: " nonincreasing"
    end
  end
end
