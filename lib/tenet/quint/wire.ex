defmodule Tenet.Quint.Wire do
  @moduledoc false

  @limit 64 * 1024
  @max_integer 9_007_199_254_740_991
  @projections ~r/\A[ \t\r\n]*(0|-?[1-9][0-9]*)[ \t]*\r?\n[ \t\r\n]*("[^\r\n]*")[ \t\r\n]*\z/

  @doc "Builds the pure checker expression, reporting invalid events by 1-based position."
  @spec encode([term()], boolean()) :: {:ok, String.t()} | {:error, term()}
  def encode(events, complete) when is_list(events) and is_boolean(complete) do
    encode_events(events, 1, "tenet([", "], #{complete})")
  end

  def encode(_, _), do: {:error, :invalid_input}

  @doc "Decodes an integer and a JSON rule name against the original trace boundary."
  @spec decode(binary(), non_neg_integer(), boolean()) ::
          :ok | {:violation, integer(), String.t()} | {:error, term()}
  def decode(output, _, _) when byte_size(output) > @limit, do: {:error, :output_too_large}

  def decode(output, count, complete)
      when is_binary(output) and is_integer(count) and count >= 0 and is_boolean(complete) do
    with {:ok, number, rule} <- projections(output),
         true <- byte_size(number) <= byte_size(Integer.to_string(-2 - count)) do
      verdict(String.to_integer(number), rule, count, complete)
    else
      _ -> {:error, :invalid_output}
    end
  end

  def decode(_, _, _), do: {:error, :invalid_input}

  @doc false
  @spec projections(binary()) :: {:ok, String.t(), String.t()} | {:error, :invalid_output}
  def projections(output) do
    with [number, label] <- Regex.run(@projections, output, capture: :all_but_first),
         {:ok, rule} when is_binary(rule) <- JSON.decode(label) do
      {:ok, number, rule}
    else
      _ -> {:error, :invalid_output}
    end
  end

  defp verdict(0, "", _, _), do: :ok

  defp verdict(index, label, count, _) when index <= -2 and index >= -2 - count do
    case label do
      "tenet:inconclusive" -> {:error, {:search, {:inconclusive, -2 - index}}}
      "tenet:invalid_model" -> {:error, {:search, {:invalid_model, -2 - index}}}
      _ -> {:error, :invalid_verdict}
    end
  end

  defp verdict(index, rule, count, complete)
       when rule != "" and
              (index == -1 or index in 1..count//1 or (complete and index == count + 1)),
       do: {:violation, index, rule}

  defp verdict(_, _, _, _), do: {:error, :invalid_verdict}

  defp encode_events(_, _, acc, suffix) when byte_size(acc) + byte_size(suffix) > @limit,
    do: {:error, :input_too_large}

  defp encode_events([], _, acc, suffix), do: {:ok, acc <> suffix}

  # Even one-digit IDs need three bytes each with their separators.
  defp encode_events([event | _], _, _, _) when tuple_size(event) > div(@limit, 3) + 1,
    do: {:error, :input_too_large}

  defp encode_events([event | rest], index, acc, suffix) do
    case encode_event(event) do
      :error ->
        {:error, {:invalid_event, index}}

      encoded ->
        separator = if index == 1, do: "", else: ", "
        encode_events(rest, index + 1, acc <> separator <> encoded, suffix)
    end
  end

  defp encode_events(_, _, _, _), do: {:error, :invalid_input}

  defp encode_event(tag) when is_atom(tag), do: tagged(tag, [])

  defp encode_event(event) when is_tuple(event) and tuple_size(event) >= 2 do
    [tag | ids] = Tuple.to_list(event)
    tagged(tag, ids)
  end

  defp encode_event(_), do: :error

  defp tagged(tag, ids) when is_atom(tag) do
    name = Atom.to_string(tag)

    if name =~ ~r/\A[a-z][a-z0-9_]*\z/ and
         Enum.all?(ids, &(&1 in -@max_integer..@max_integer)) do
      ~s|("#{name}", [#{Enum.map_join(ids, ", ", &Integer.to_string/1)}])|
    else
      :error
    end
  end

  defp tagged(_, _), do: :error
end
