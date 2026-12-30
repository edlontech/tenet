defmodule Tenet.Discovery.Pager do
  @moduledoc false
  alias Tenet.Discovery.Projection
  alias Tenet.Quint.Discovery, as: Codec
  @families [:conservation, :exclusion, :implication, :precedence, :monotonicity]
  @block 128

  @doc "The rule families in catalog order. A family's wire ID is its 1-based position."
  @spec families() :: [atom()]
  def families, do: @families

  @doc """
  Generates the catalog for `families`, evaluates it on every history and classifies the totals.

  The limits cap histories per page and rules per block. They exist to force paging in tests.
  """
  @spec mine(map(), [atom()], pos_integer(), pos_integer()) ::
          {:ok, [map()]} | {:error, {atom(), atom() | {:candidate_budget, pos_integer()}}}
  def mine(e, families, history_limit \\ 1000, rule_limit \\ @block) do
    s = e.schema
    n = length(s.tags)
    widths = [n, length(s.numbers), n + length(s.flags), n]
    fs = for {f, i} <- Enum.with_index(@families, 1), f in families, do: i
    schema = [widths, fs]
    [[count]] = call(schema, %{op: 1, n: 0})
    if count > 10_000, do: throw({:catalog, {:candidate_budget, count}})

    rules =
      1..count//1
      |> Enum.chunk_every(400)
      |> Enum.flat_map(fn ids ->
        call(schema ++ [[hd(ids) - 1, length(ids)]], %{
          op: 2,
          n: 0,
          widths: widths,
          families: fs,
          ids: ids
        })
      end)

    if Enum.uniq_by(rules, &tl/1) != rules, do: throw({:catalog, :duplicate_rule})
    run(e, rules, false, history_limit, min(@block, rule_limit))
  catch
    :throw, reason -> {:error, reason}
  end

  @doc """
  Evaluates frozen descriptors on fresh evidence, without the discovery eligibility filter.

  When a page fails, the third element holds the contradictions already witnessed.
  """
  @spec check(map(), [map()]) ::
          {:ok, [map()]} | {:error, {atom(), atom()}} | {:error, {atom(), atom()}, [map()]}
  def check(e, descriptors) do
    run(e, Enum.map(descriptors, & &1.row), true, 1000, @block)
  catch
    :throw, reason -> {:error, reason}
  end

  defp run(e, rules, frozen, history_limit, rule_limit) do
    rules
    |> Enum.chunk_every(rule_limit)
    |> Enum.reduce_while({:ok, []}, fn block, {:ok, prior} ->
      case evaluate(e, block, history_limit) do
        {:ok, votes} ->
          classify(e, block, votes, frozen, prior)

        {:error, reason, votes} ->
          failed(e, block, votes, frozen, prior, reason)
      end
    end)
    |> case do
      {:ok, blocks} -> {:ok, blocks |> Enum.reverse() |> Enum.concat()}
      error -> error
    end
  end

  defp classify(e, block, votes, frozen, prior) do
    rows =
      Enum.zip_with(block, votes, fn rule, [_id | stats] -> [rule, stats] end) |> Enum.concat()

    ctx = %{op: 4, n: length(e.groups), ids: Enum.map(block, &hd/1), frozen: frozen}
    statuses = call([[if(frozen, do: 1, else: 0)] | rows], ctx)

    findings =
      for {rule, summary, [_, s]} <- Enum.zip([block, votes, statuses]), s != 0 do
        finding(e, rule, summary, s)
      end

    {:cont, {:ok, [findings | prior]}}
  catch
    :throw, reason -> failed(e, block, votes, frozen, prior, reason)
  end

  defp failed(_, _, _, false, _, reason), do: {:halt, {:error, reason}}

  defp failed(e, block, votes, true, prior, reason) do
    # Keep only witnesses already returned by Quint. Partial support is not a verdict.
    partial =
      for {rule, [_, _, bad | _] = vote} <- Enum.zip(block, votes || []), bad > 0 do
        finding(e, rule, vote, 2)
      end

    known = [partial | prior] |> Enum.reverse() |> Enum.concat()
    {:halt, {:error, reason, known}}
  end

  defp evaluate(e, block, limit) do
    order_only = Enum.all?(block, fn [_, f | _] -> f == 4 end)

    e.groups
    |> Stream.map(&history(&1, order_only, e))
    |> pages(block, limit)
    |> Enum.reduce_while({:ok, nil}, fn page, {:ok, acc} ->
      evaluate_page(page, block, acc, e.positions)
    end)
  end

  defp evaluate_page([:too_large], _, acc, _), do: {:halt, {:error, {:encode, :too_large}, acc}}

  defp evaluate_page(page, block, acc, positions) do
    sizes = Map.new(page, fn [key, c, n | _] -> {key, {n, rem(c, 2) == 1}} end)
    rows = call(block ++ page, %{op: 3, n: length(page), groups: sizes, rules: block})
    votes = if acc, do: Enum.zip_with(acc, rows, &merge(&1, &2, positions)), else: rows
    {:cont, {:ok, votes}}
  catch
    :throw, reason -> {:halt, {:error, reason, acc}}
  end

  defp history(g, order_only, e) do
    case if order_only, do: [], else: Projection.rows(g, e.schema) do
      :too_large -> :too_large
      rows -> encode_history(g, List.flatten(rows), e)
    end
  end

  defp encode_history(g, rows, e) do
    n = length(g.events)
    complete = if g.complete, do: 1, else: 0

    if e.scope == :identity do
      positions = Enum.map(1..n//1, &e.positions[{g.key, &1}].event)
      trace = e.positions[{g.key, 0}].trace
      [g.key, complete + 2, n | g.events ++ [trace | positions] ++ rows]
    else
      [g.key, complete, n | g.events ++ rows]
    end
  end

  # Each appended row adds its JSON length plus one comma. Reserve the
  # widest possible header and footer; Codec checks the actual frame too.
  defp pages(stream, block, limit) do
    ctx = %{op: 3, batch: 9_007_199_254_740_991, n: limit}
    base = byte_size(JSON.encode!(Codec.frame(block, ctx))) + 24

    Stream.chunk_while(
      stream,
      {[], base, 0},
      fn row, {rows, size, n} ->
        bytes = if row == :too_large, do: 65_537, else: byte_size(JSON.encode!(row)) + 1

        if n > 0 and (n == limit or size + bytes > 65_536) do
          {:cont, Enum.reverse(rows), {[row], base + bytes, 1}}
        else
          {:cont, {[row | rows], size + bytes, n + 1}}
        end
      end,
      fn {rows, _, _} = acc -> {:cont, Enum.reverse(rows), acc} end
    )
  end

  # Adds two summaries of one rule from different pages. Layout in `Tenet.Quint.Discovery`.
  defp merge([id, a, b, c, d, k, p | bounds], [id, w, x, y, z, j, q | more], positions) do
    witness = Enum.min_by([[k, p], [j, q]], fn [key, pos] -> order(positions[{key, pos}]) end)
    [id, a + w, b + x, c + y, d + z] ++ witness ++ ranges(bounds, more)
  end

  defp order(nil), do: {1001, 0}
  defp order(%{phase: :initial, trace: i}), do: {i, 0}
  defp order(%{phase: :completion, trace: i, event_count: n}), do: {i, n + 1}
  defp order(%{trace: i, event: p}), do: {i, p}

  defp ranges([], ys), do: ys
  defp ranges(xs, []), do: xs
  defp ranges([a, b | xs], [x, y | ys]), do: [min(a, x), max(b, y) | ranges(xs, ys)]

  # Pairs a rule row with its merged summary row.
  defp finding(e, [_, f, t, k | args] = rule, [_, a, b, c, d, key, pos | _], status) do
    {left, right} = Enum.split(args, k)
    timing = if t == 1, do: :completion, else: :always

    descriptor = %{
      family: Enum.at(@families, f - 1),
      left: left,
      right: right,
      timing: timing,
      row: rule
    }

    %{
      descriptor: descriptor,
      scope: e.scope,
      timing: timing,
      status: Enum.at([nil, :supported, :contradicted, :inconclusive], status),
      counts: %{supported: a, contradicted: b, inconclusive: c, not_applicable: d},
      witness: Map.get(e.positions, {key, pos})
    }
  end

  defp call(rows, ctx) do
    ctx = Map.put(ctx, :batch, System.unique_integer([:positive, :monotonic]))

    case Codec.call(rows, ctx) do
      {:ok, body} -> body
      {:error, reason} -> throw(reason)
    end
  end
end
