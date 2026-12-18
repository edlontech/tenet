defmodule Tenet.Quint.Discovery do
  @moduledoc false
  alias Tenet.Quint.CLI
  @limit 65_536
  @max 9_007_199_254_740_991

  def encode(rows) do
    true = numeric?(rows)
    input = "batch(" <> JSON.encode!(rows) <> ")\n.exit\n"
    if byte_size(input) <= @limit, do: {:ok, input}, else: {:error, {:encode, :too_large}}
  rescue
    _ -> {:error, {:encode, :invalid_rows}}
  end

  defp numeric?(rows) do
    is_list(rows) and
      Enum.all?(rows, fn xs -> is_list(xs) and Enum.all?(xs, &(&1 in -@max..@max)) end)
  end

  def frame(rows, %{op: op, batch: id, n: n}) do
    fields = [op, id, length(rows), n]
    [[1 | fields] | rows] ++ [[-1 | fields]]
  end

  # Includes brackets, indentation, line breaks and the two frame markers.
  def reply_bound(%{op: 1}), do: 256
  def reply_bound(%{op: 2, ids: ids}), do: 256 + 160 * length(ids)
  def reply_bound(%{op: 3, rules: rules}), do: 256 + 480 * length(rules)
  def reply_bound(%{op: 4, ids: ids}), do: 256 + 32 * length(ids)

  def call(rows, ctx) do
    with true <- reply_bound(ctx) <= @limit,
         {:ok, input} <- encode(frame(rows, ctx)),
         {:ok, out} <- CLI.batch(CLI.entry(), input) do
      decode(out, ctx)
    else
      false -> {:error, {:decode, :too_large}}
      {:error, :batch_failed} -> {:error, {:run, :batch_failed}}
      error -> error
    end
  end

  def decode(output, ctx) do
    true = byte_size(output) <= @limit
    [_ | rest] = rows = JSON.decode!(output)
    true = numeric?(rows)
    body = Enum.drop(rest, -1)
    ^rows = frame(body, ctx)
    true = valid?(body, ctx)
    {:ok, body}
  rescue
    _ -> {:error, {:decode, :invalid_frame}}
  end

  defp valid?([[x]], %{op: 1}), do: x in 0..10_001

  defp valid?(rows, %{op: 2, ids: ids} = ctx) do
    Enum.map(rows, &hd/1) == ids and Enum.all?(rows, &descriptor?(&1, ctx)) and
      Enum.uniq_by(rows, &tl/1) == rows
  end

  defp valid?(rows, %{op: 3, rules: rules} = ctx) do
    length(rows) == length(rules) and
      Enum.zip(rows, rules) |> Enum.all?(fn {row, rule} -> summary?(row, rule, ctx) end)
  end

  defp valid?(rows, %{op: 4, ids: ids} = ctx) do
    allowed = if Map.get(ctx, :frozen, false), do: 1..3, else: 0..3
    Enum.map(rows, &hd/1) == ids and Enum.all?(rows, fn [_, s] -> s in allowed end)
  end

  defp valid?(_, _), do: false

  defp descriptor?([_, f, t, k | xs], ctx) do
    {l, r} = Enum.split(xs, k)
    true = f in ctx.families and k == length(l) and t in 0..1
    true = Enum.sort(l) == l and Enum.sort(r) == r
    true = f == 5 or Enum.uniq(xs) == xs
    operands?(f, t, l, r, ctx.widths)
  end

  defp operands?(1, _, l, r, [a, b, _, _]),
    do: length(l) in 1..3 and length(r) in 1..3 and hd(l) < hd(r) and within?(l ++ r, 0, a + b)

  defp operands?(2, _, l, [], [a, b, c, _]), do: length(l) in 2..3 and within?(l, a + b, c)
  defp operands?(3, _, l, [x], [a, b, c, _]), do: length(l) in 1..2 and within?([x | l], a + b, c)
  defp operands?(4, 0, [x], [y], [_, _, _, d]), do: within?([x, y], 0, d)
  defp operands?(5, 0, [x], [dir], [a, b, _, _]), do: dir in [-1, 1] and within?([x], a, b)
  defp operands?(_, _, _, _, _), do: false
  defp within?(xs, start, n), do: Enum.all?(xs, &(&1 in start..(start + n - 1)//1))

  defp summary?([id, a, b, c, d, key, pos | bounds], [id, f, t, _ | xs], ctx) do
    true = Enum.all?([a, b, c, d], &(&1 >= 0)) and a + b + c + d == ctx.n
    true = witness?(b, key, pos, f, t, ctx.groups)

    pairs =
      case f do
        1 -> length(xs)
        2 -> length(xs)
        3 when c == ctx.n -> 0
        4 -> 0
        _ -> 1
      end

    bounds?(bounds, pairs, f)
  end

  defp bounds?(bounds, pairs, f) do
    length(bounds) == pairs * 2 and
      Enum.all?(Enum.chunk_every(bounds, 2), fn [lo, hi] ->
        lo <= hi and (f == 1 or (lo >= 0 and hi <= 1))
      end)
  end

  defp witness?(0, key, pos, _, _, _), do: key == 0 and pos == 0

  defp witness?(_, key, pos, f, t, groups) do
    {n, complete} = Map.fetch!(groups, key)

    cond do
      t == 1 -> complete and pos == n + 1
      f in [4, 5] -> pos in 1..n//1
      true -> pos in 0..n
    end
  end
end
