defmodule Tenet.ModelChecking.Trace do
  @moduledoc false
  alias Tenet.ModelChecking.Artifact

  @doc "Reads and validates an ITF trace from disk."
  @spec load(Path.t()) :: {:ok, map()} | {:error, {:trace, atom()}}
  def load(path) do
    case Artifact.read(path) do
      {:ok, itf} -> validate(itf)
      {:error, reason} -> {:error, {:trace, reason}}
    end
  end

  @doc "Checks ITF variable bindings, state values and the optional loop index."
  @spec validate(term()) :: {:ok, map()} | {:error, {:trace, atom()}}
  def validate(%{"states" => [first | _] = states, "vars" => vars} = itf) when is_list(vars) do
    params = Map.get(itf, "params", [])

    if data?(itf) and is_list(params) and names?(params ++ vars) and
         is_map(Map.get(itf, "#meta", %{})) and bound?(first, params) and
         Enum.all?(states, &state?(&1, vars)) and valid_loop?(itf, length(states)) do
      {:ok, itf}
    else
      {:error, {:trace, :invalid_itf}}
    end
  end

  def validate(_), do: {:error, {:trace, :invalid_itf}}

  defp names?(names), do: Enum.all?(names, &name?/1) and Enum.uniq(names) == names
  defp name?(key), do: is_binary(key) and not String.starts_with?(key, "#")
  defp valid_loop?(%{"loop" => i}, n), do: is_integer(i) and i >= 0 and i < n
  defp valid_loop?(_, _), do: true
  defp bound?(state, names), do: is_map(state) and Enum.all?(names, &Map.has_key?(state, &1))

  defp state?(state, vars) do
    bound?(state, vars) and is_map(Map.get(state, "#meta", %{})) and
      record?(Map.delete(state, "#meta"))
  end

  # Revalidate in-memory data too, including arbitrary producer metadata.
  defp data?(x) when is_binary(x), do: String.valid?(x)

  defp data?(x) when is_struct(x), do: false

  defp data?(x) when is_map(x),
    do: Enum.all?(x, fn {k, v} -> is_binary(k) and String.valid?(k) and data?(v) end)

  defp data?(x) when is_list(x), do: not List.improper?(x) and Enum.all?(x, &data?/1)
  defp data?(x), do: is_boolean(x) or is_number(x) or is_nil(x)

  defp record?(x), do: Enum.all?(x, fn {k, v} -> name?(k) and value?(v) end)

  defp value?(%{"#bigint" => n} = v) when map_size(v) == 1,
    do: is_binary(n) and Regex.match?(~r/\A-?[0-9]+\z/, n)

  defp value?(%{"#tup" => xs} = v) when map_size(v) == 1, do: is_list(xs) and value?(xs)
  defp value?(%{"#set" => xs} = v) when map_size(v) == 1, do: is_list(xs) and value?(xs)

  defp value?(%{"#map" => pairs} = v) when map_size(v) == 1 do
    is_list(pairs) and Enum.all?(pairs, &match?([_, _], &1)) and value?(pairs) and
      Enum.uniq_by(pairs, &hd/1) == pairs
  end

  defp value?(v) when is_map(v), do: record?(v)
  defp value?(v) when is_list(v), do: Enum.all?(v, &value?/1)
  defp value?(v), do: is_boolean(v) or is_binary(v) or is_integer(v)

  @doc "Builds a finite trace for translation, requiring a cycle count only for loops."
  @spec expand(map(), pos_integer() | nil) :: {:ok, map()} | {:error, {:trace, atom()}}
  def expand(itf, cycles) do
    with {:ok, states} <- unroll(itf["states"], itf["loop"], cycles) do
      {:ok,
       %{
         states: states,
         vars: itf["vars"],
         params: Map.get(itf, "params", []),
         meta: Map.get(itf, "#meta", %{}),
         loop_start: itf["loop"],
         cycles: cycles
       }}
    end
  end

  defp unroll(states, nil, nil) when length(states) <= 10_000, do: {:ok, states}

  defp unroll(states, i, k)
       when is_integer(i) and i >= 0 and i < length(states) and k in 1..1000 and
              i + 1 + k * (length(states) - i) <= 10_000 do
    {prefix, [entry | tail]} = Enum.split(states, i)
    lap = tail ++ [entry]
    {:ok, prefix ++ [entry | Enum.concat(List.duplicate(lap, k))]}
  end

  defp unroll(_, _, _), do: {:error, {:trace, :invalid_expansion}}

  @doc "Saves an ITF trace without overwriting existing Tenet metadata or files."
  @spec save(Path.t(), map(), map()) :: :ok | {:error, atom()}
  def save(_, %{"#meta" => %{"tenet" => _}}, _), do: {:error, :namespace_collision}

  def save(path, itf, metadata) do
    meta = Map.put(Map.get(itf, "#meta", %{}), "tenet", Map.put(metadata, :version, 1))
    Artifact.publish(path, Map.put(itf, "#meta", meta))
  end
end
