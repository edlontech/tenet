defmodule Tenet.Discovery.Projection do
  @moduledoc false
  alias Tenet.Quint
  alias Tenet.Quint.Inputs
  alias Tenet.Quint.Wire
  @max 9_007_199_254_740_991
  @common [:complete, :assumptions]
  @bridge [:initial, :project]

  def traces(corpus, opts) do
    opts = options!(opts, @common ++ @bridge ++ [:identity])
    plan = trace_plan(opts)
    traces = validate!(corpus)

    tags =
      traces
      |> Enum.flat_map(&Enum.map(&1, fn event -> tag(event) end))
      |> Enum.uniq()
      |> Enum.sort()

    plan = Map.put(plan, :schema, schema(tags, plan.initial))
    {:ok, {project(traces, plan, opts), plan}}
  catch
    _, _ -> {:error, {:projection, :invalid_input}}
  end

  def model(path, opts) do
    options!(opts, [:assumptions, :seed, :samples, :steps, :project, :terminal?])
    true = is_integer(opts[:seed]) and opts[:seed] >= 0
    true = opts[:samples] in 1..1000 and opts[:steps] in 1..1000
    project = Keyword.get(opts, :project, fn _ -> %{} end)
    terminal = Keyword.get(opts, :terminal?, fn _ -> false end)
    true = is_function(project, 1) and is_function(terminal, 1)

    groups =
      path
      |> Quint.prepare!()
      |> Inputs.fold_states!(opts, [], fn states, i, acc ->
        [walk(states, i + 1, project, terminal) | acc]
      end)
      |> Enum.reverse()

    tags = for {_, _, _, _, _, steps} <- groups, {name, _, _} <- steps, uniq: true, do: name
    schema = schema(Enum.sort(tags), elem(hd(groups), 4))
    plan = %{source: :quint_sample, identity: nil, schema: schema}
    evidence = evidence(groups, plan, opts, :quint_sample)

    evidence =
      if tags == ["step"],
        do: Map.update!(evidence, :limitations, &[:generic_step | &1]),
        else: evidence

    {:ok,
     {Map.put(evidence, :campaign, Map.new(Keyword.take(opts, [:seed, :samples, :steps]))), plan}}
  catch
    _, _ -> {:error, {:model, :invalid_sample}}
  end

  defp walk([init | states], i, project, terminal) do
    initial = project.(init)

    steps =
      Enum.with_index(states, 1)
      |> Enum.map(fn {state, pos} ->
        name = Map.fetch!(state, "mbt::actionTaken")
        true = is_binary(name) and label?(name) and name != "init"
        {name, pos, project.(state)}
      end)

    complete = terminal.(List.last(states))
    true = is_boolean(complete)
    {i, nil, length(states), complete, initial, steps}
  end

  def fresh(corpus, %{source: :quint_sample, schema: schema}, opts) do
    options!(opts, @common ++ @bridge)
    traces = validate!(corpus)
    plan = trace_plan(opts)

    if is_nil(plan.project) and schema.numbers ++ schema.flags != [] do
      {:error, {:projection, :missing_bridge}}
    else
      ^schema = schema(schema.tags, plan.initial)
      {:ok, project(traces, Map.put(plan, :schema, schema), opts)}
    end
  catch
    _, _ -> {:error, {:projection, :invalid_input}}
  end

  def fresh(corpus, plan, opts) do
    opts = options!(opts, @common)
    {:ok, project(validate!(corpus), plan, opts)}
  catch
    _, _ -> {:error, {:projection, :invalid_input}}
  end

  def options!(opts, keys) do
    true = Keyword.keyword?(opts)
    true = Keyword.keys(opts) -- keys == []
    true = is_boolean(Keyword.get(opts, :complete, false))
    labels = Keyword.get(opts, :assumptions, [])
    true = is_list(labels) and Enum.all?(labels, &label?/1)
    opts
  end

  defp label?(x) when is_atom(x), do: label?(Atom.to_string(x))
  defp label?(x) when is_binary(x), do: Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, x)
  defp label?(_), do: false

  def validate!(corpus) do
    true = length(corpus) in 1..1000

    Enum.each(corpus, fn trace ->
      true = length(trace) in 1..1000
      true = Enum.all?(trace, &match?({:ok, _}, Wire.encode([&1], false)))
    end)

    corpus
  end

  defp trace_plan(opts) do
    true = not Keyword.has_key?(opts, :identity) or is_function(opts[:identity], 1)

    if Keyword.has_key?(opts, :initial) or Keyword.has_key?(opts, :project) do
      true = is_map(opts[:initial]) and is_function(opts[:project], 2)
    end

    %{
      source: :elixir_trace,
      identity: opts[:identity],
      initial: Keyword.get(opts, :initial, %{}),
      project: opts[:project]
    }
  end

  defp tag(event) when is_tuple(event), do: tag(elem(event, 0))
  defp tag(event), do: Atom.to_string(event)

  defp schema(tags, facts) when is_map(facts) do
    {flags, numbers} =
      facts |> Map.keys() |> Enum.sort() |> Enum.split_with(&is_boolean(facts[&1]))

    true = Enum.all?(Map.keys(facts), &(is_atom(&1) and label?(&1)))
    true = Enum.all?(numbers, &(facts[&1] in -@max..@max))
    %{tags: tags, numbers: numbers, flags: flags}
  end

  defp project(traces, plan, opts) do
    groups =
      traces
      |> Enum.with_index(1)
      |> Enum.flat_map(&trace_groups(&1, plan, Keyword.get(opts, :complete, false)))

    evidence(groups, plan, opts, :elixir_trace)
  end

  defp trace_groups({events, trace}, plan, complete) do
    n = length(events)
    project = plan.project || fn _, state -> state end

    events
    |> Enum.with_index(1)
    |> partition(plan.identity)
    |> Enum.map(fn {id, items} ->
      {steps, _} =
        Enum.map_reduce(items, plan.initial, fn {event, pos}, state ->
          facts = project.(event, state)
          {{tag(event), pos, facts}, facts}
        end)

      {trace, id, n, complete, plan.initial, steps}
    end)
  end

  defp partition(items, nil), do: [{nil, items}]

  defp partition(items, identity) do
    items
    |> Enum.group_by(fn {event, _} ->
      id = identity.(event)
      true = id in -@max..@max
      id
    end)
    |> Enum.sort_by(fn {_, [{_, i} | _]} -> i end)
  end

  defp evidence(groups, plan, opts, source) do
    schema = plan.schema
    ids = Map.new(Enum.with_index(schema.tags))
    width = 2 * map_size(ids) + length(schema.numbers) + length(schema.flags)
    cells = width * Enum.sum_by(groups, &(length(elem(&1, 5)) + 1))

    {histories, positions} =
      groups
      |> Enum.with_index(1)
      |> Enum.map_reduce(%{}, fn {group, key}, acc ->
        {trace, id, n, complete, initial, steps} = group
        base = if id, do: %{trace: trace, id: id}, else: %{trace: trace}
        positions = coordinates(acc, base, key, steps, n)
        events = Enum.map(steps, fn {name, _, _} -> Map.get(ids, name, -1) end)

        facts = [initial | Enum.map(steps, &elem(&1, 2))]
        Enum.each(facts, fn state -> ^schema = schema(schema.tags, state) end)

        rows =
          if cells > 65_536, do: {:compact, facts, width}, else: expand(schema, events, facts)

        {%{key: key, complete: complete, events: events, rows: rows}, positions}
      end)

    scope = if plan.identity, do: :identity, else: :trace
    limits = if plan.identity, do: [], else: [:aggregate_only]

    limits =
      if schema.numbers ++ schema.flags == [], do: limits, else: [:projected_facts | limits]

    %{
      source: source,
      schema: schema,
      scope: scope,
      groups: histories,
      positions: positions,
      assumptions: Enum.map(Keyword.get(opts, :assumptions, []), &to_string/1),
      limits: %{traces: 1000, events: 1000, candidates: 10_000, bytes: 65_536},
      limitations: limits
    }
  end

  defp coordinates(acc, base, key, steps, n) do
    acc = Map.put(acc, {key, 0}, Map.put(base, :phase, :initial))

    acc =
      Map.put(
        acc,
        {key, length(steps) + 1},
        Map.merge(base, %{phase: :completion, event_count: n})
      )

    steps
    |> Enum.with_index(1)
    |> Enum.reduce(acc, fn {{_, pos, _}, local}, out ->
      Map.put(out, {key, local}, Map.merge(base, %{phase: :event, event: pos}))
    end)
  end

  # Delay the event-by-column expansion for wide corpora until after preflight.
  def rows(%{rows: {:compact, facts, width}, events: events}, schema) do
    if width * length(facts) > 32_768, do: :too_large, else: expand(schema, events, facts)
  end

  def rows(%{rows: rows}, _schema), do: rows

  defp expand(schema, events, [initial | facts]) do
    ids = 0..(length(schema.tags) - 1)//1

    {rows, _} =
      Enum.map_reduce(Enum.zip(events, facts), %{}, fn {tag, state}, counts ->
        counts = Map.update(counts, tag, 1, &(&1 + 1))
        {row(schema, ids, counts, state), counts}
      end)

    [row(schema, ids, %{}, initial) | rows]
  end

  defp row(schema, ids, counts, facts) do
    counters = Enum.map(ids, &Map.get(counts, &1, 0))

    counters ++
      Enum.map(schema.numbers, &Map.fetch!(facts, &1)) ++
      Enum.map(counters, &bit(&1 > 0)) ++ Enum.map(schema.flags, &bit(Map.fetch!(facts, &1)))
  end

  defp bit(true), do: 1
  defp bit(false), do: 0
end
