defmodule Tenet.Discovery.Pager do
  @moduledoc false
  alias Tenet.Quint.Discovery, as: Codec
  @families [:conservation, :exclusion, :implication, :precedence, :monotonicity]
  @block 128

  def families, do: @families

  def mine(e, families, history_limit \\ 1000, rule_limit \\ @block) do
    s = e.schema
    n = length(s.tags)
    widths = [n, length(s.numbers), n + length(s.flags), n]
    fs = for {f, i} <- Enum.with_index(@families, 1), f in families, do: i
    schema = [widths, fs]
    [[count]] = call(schema, %{op: 1, n: 0})
    if count > 10_000, do: throw({:catalog, :candidate_budget})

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

  def check(e, descriptors) do
    run(e, Enum.map(descriptors, & &1.row), true, 1000, @block)
  catch
    :throw, reason -> {:error, reason}
  end

  defp run(e, rules, frozen, history_limit, rule_limit) do
    findings =
      rules
      |> Enum.chunk_every(rule_limit)
      |> Enum.flat_map(fn block ->
        votes = evaluate(e.groups, block, history_limit)

        rows =
          Enum.zip_with(block, votes, fn rule, [_id | stats] -> [rule, stats] end)
          |> Enum.concat()

        ctx = %{op: 4, n: length(e.groups), ids: Enum.map(block, &hd/1)}
        statuses = call([[if(frozen, do: 1, else: 0)] | rows], ctx)

        for {rule, summary, [_, s]} <- Enum.zip([block, votes, statuses]), s != 0 do
          finding(e, rule, summary, s)
        end
      end)

    {:ok, findings}
  end

  defp evaluate(groups, block, limit) do
    order_only = Enum.all?(block, fn [_, f | _] -> f == 4 end)

    groups
    |> Stream.map(&history(&1, order_only))
    |> pages(block, limit)
    |> Enum.reduce(nil, fn page, acc ->
      sizes = Map.new(page, fn [key, c, n | _] -> {key, {n, c == 1}} end)
      rows = call(block ++ page, %{op: 3, n: length(page), groups: sizes, rules: block})
      if acc, do: Enum.zip_with(acc, rows, &merge/2), else: rows
    end)
  end

  defp history(g, order_only) do
    rows = if order_only, do: [], else: List.flatten(g.rows)
    [g.key, if(g.complete, do: 1, else: 0), length(g.events) | g.events ++ rows]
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
        bytes = byte_size(JSON.encode!(row)) + 1

        cond do
          base + bytes > 65_536 ->
            throw({:encode, :too_large})

          n == limit or size + bytes > 65_536 ->
            {:cont, Enum.reverse(rows), {[row], base + bytes, 1}}

          true ->
            {:cont, {[row | rows], size + bytes, n + 1}}
        end
      end,
      fn {rows, _, _} = acc -> {:cont, Enum.reverse(rows), acc} end
    )
  end

  defp merge([id, a, b, c, d, k, p | bounds], [id, w, x, y, z, j, q | more]) do
    witness = if b > 0, do: [k, p], else: [j, q]
    [id, a + w, b + x, c + y, d + z] ++ witness ++ ranges(bounds, more)
  end

  defp ranges([], ys), do: ys
  defp ranges(xs, []), do: xs
  defp ranges([a, b | xs], [x, y | ys]), do: [min(a, x), max(b, y) | ranges(xs, ys)]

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
