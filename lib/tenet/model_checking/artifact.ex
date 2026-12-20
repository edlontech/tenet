defmodule Tenet.ModelChecking.Artifact do
  @moduledoc false
  @limit 8 * 1024 * 1024

  @doc "Reads a JSON object from a regular file, rejecting duplicate keys and files over 8 MiB."
  @spec read(Path.t()) :: {:ok, map()} | {:error, atom()}
  # Paths are caller-selected or private verifier outputs, not fields read from JSON.
  # sobelow_skip ["Traversal.FileModule"]
  def read(path) do
    with {:ok, %{type: :regular}} <- File.stat(path),
         # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
         {:ok, data} <- File.open(path, [:read, :binary], &IO.binread(&1, @limit + 1)) do
      decode(data)
    else
      {:ok, _} -> {:error, :not_regular}
      error -> error
    end
  end

  @doc "Writes up to 8 MiB of JSON without replacing an existing file."
  @spec publish(Path.t(), map()) :: :ok | {:error, atom()}
  def publish(path, object) do
    data = JSON.encode!(object)
    if byte_size(data) > @limit, do: {:error, :too_large}, else: write(path, data)
  end

  # The caller supplies :save_to and Tenet creates the temporary file beside it.
  # sobelow_skip ["Traversal.FileModule"]
  defp write(path, data) do
    tmp = path <> ".#{System.pid()}.#{System.unique_integer([:positive])}"

    with {:ok, io} <- File.open(tmp, [:write, :exclusive, :binary]) do
      try do
        result = with :ok <- File.chmod(tmp, 0o600), do: :file.write(io, data)
        closed = File.close(io)
        with :ok <- result, :ok <- closed, do: File.ln(tmp, path)
      after
        File.rm(tmp)
      end
    end
  end

  defp decode({:error, _}), do: {:error, :read_failed}
  defp decode(:eof), do: {:error, :invalid_json}
  defp decode(data) when byte_size(data) > @limit, do: {:error, :too_large}

  defp decode(data) do
    case JSON.decode(data, nil,
           object_start: fn _ -> %{} end,
           object_push: &insert/3,
           object_finish: &{&1, &2}
         ) do
      {object, _, ""} when is_map(object) -> {:ok, object}
      _ -> {:error, :invalid_json}
    end
  catch
    :duplicate -> {:error, :invalid_json}
  end

  defp insert(key, _, acc) when is_map_key(acc, key), do: throw(:duplicate)
  defp insert(key, value, acc), do: Map.put(acc, key, value)
end
