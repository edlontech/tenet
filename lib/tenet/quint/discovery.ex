defmodule Tenet.Quint.Discovery do
  @moduledoc """
  Internal codec for the bundled `quint/discovery/discovery.qnt` entry. Every value is an integer.

  A v1 frame is `[1, op, batch, body_rows, groups]`, the body rows, then the same
  row starting with `-1`. Quint replies with the same header and footer around its rows.

  | op | request body | reply rows |
  | --- | --- | --- |
  | 1 count | `[counters, numbers, facts, tags]` widths, then family IDs | `[count]`, 10001 when over budget |
  | 2 page | the same, then `[offset, limit]` | one rule per row |
  | 3 evaluate | rules, then `groups` histories | one summary per rule |
  | 4 classify | `[frozen]`, then each rule followed by its summary without the ID | `[id, status]` |

  - Rule: `[id, family, timing, left_length | left ++ right]`. Families are 1 conservation,
    2 exclusion, 3 implication, 4 precedence and 5 monotonicity. Timing is 0 always or
    1 completion. Operands are zero-based snapshot columns, except that precedence uses
    tag IDs and the right side of monotonicity is 1 (nondecreasing) or -1.
  - Snapshot columns: a counter per tag, projected numbers, a seen flag per tag, projected flags.
  - History: `[key, mode, n | tags ++ snapshots]` with `n` event tags and `n + 1` flattened
    snapshots, init first. Mode bit 0 marks a complete trace. Bit 1 inserts
    `[trace | original_positions]` after the tags, for groups split by identity.
  - Summary: `[id, supported, contradicted, inconclusive, not_applicable, key, position | bounds]`.
    `key` and `position` locate the first contradiction, `0, 0` when there is none. Position 0
    is init and `n + 1` is completion. Bounds are min/max pairs that decide eligibility.
  - Status: 0 suppressed (discovery only), 1 supported, 2 contradicted, 3 inconclusive.
  """
  alias Tenet.Quint.CLI
  @limit 65_536
  @max 9_007_199_254_740_991

  @type rows :: [[integer()]]

  @doc "Builds the stdin expression for a frame. Rejects non-integers and requests over 65,536 bytes."
  @spec encode(rows()) :: {:ok, binary()} | {:error, {:encode, :too_large | :invalid_rows}}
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

  @doc "Wraps body rows in the v1 header and footer."
  @spec frame(rows(), map()) :: rows()
  def frame(rows, %{op: op, batch: id, n: n}) do
    fields = [op, id, length(rows), n]
    [[1 | fields] | rows] ++ [[-1 | fields]]
  end

  @doc "Upper bound in bytes of the reply as Quint prints it, checked before launch."
  @spec reply_bound(map()) :: pos_integer()
  # Includes brackets, indentation, line breaks and the two frame markers.
  def reply_bound(%{op: 1}), do: 256
  def reply_bound(%{op: 2, ids: ids}), do: 256 + 160 * length(ids)
  def reply_bound(%{op: 3, rules: rules}), do: 256 + 480 * length(rules)
  def reply_bound(%{op: 4, ids: ids}), do: 256 + 32 * length(ids)

  @doc "Sends one framed request to the bundled entry and returns the validated reply rows."
  @spec call(rows(), map()) :: {:ok, rows()} | {:error, {atom(), atom()}}
  def call(rows, ctx) do
    with true <- reply_bound(ctx) <= @limit,
         {:ok, input} <- encode(frame(rows, ctx)),
         {:ok, out} <- CLI.batch(CLI.entry(), input) do
      decode(out, ctx)
    else
      false -> {:error, {:decode, :too_large}}
      {:error, reason} when is_atom(reason) -> {:error, {:run, reason}}
      error -> error
    end
  end

  @doc "Strictly decodes a reply. Extra text, a wrong header or an impossible value is `:invalid_frame`."
  @spec decode(binary(), map()) :: {:ok, rows()} | {:error, {:decode, :invalid_frame}}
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
