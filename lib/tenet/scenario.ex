defmodule Tenet.Scenario do
  @moduledoc false

  @limit 65_536
  @max_integer 9_007_199_254_740_991

  @doc "Loads the ordered commands from a v1 scenario, raising on unreadable or invalid data."
  @spec load_commands!(Path.t()) :: [Tenet.command()]
  # The caller selects the file. Scenario data never selects a path.
  # sobelow_skip ["Traversal.FileModule"]
  def load_commands!(path) do
    data =
      case File.open!(path, [:read, :binary], &IO.binread(&1, @limit + 1)) do
        {:error, reason} -> raise File.Error, reason: reason, action: "read", path: path
        result -> result
      end

    with true <- is_binary(data) and byte_size(data) <= @limit,
         {:ok, %{"version" => 1, "commands" => commands} = file} when map_size(file) == 2 <-
           JSON.decode(data),
         {:ok, _} <- encode(commands) do
      commands
    else
      _ -> raise ArgumentError, "invalid v1 scenario"
    end
  end

  @doc "Validates commands and encodes a v1 JSON scenario of at most 64 KiB."
  @spec encode(term()) :: {:ok, binary()} | {:error, atom()}
  def encode(commands) when length(commands) in 1..1000 do
    if Enum.all?(commands, &valid?/1) do
      data = JSON.encode!(%{version: 1, commands: commands})
      if byte_size(data) <= @limit, do: {:ok, data}, else: {:error, :too_large}
    else
      {:error, :invalid_command}
    end
  end

  def encode(_), do: {:error, :invalid_commands}

  defp valid?([tag | args]) when is_binary(tag) and length(args) <= @limit do
    Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, tag) and
      Enum.all?(args, &(&1 in -@max_integer..@max_integer))
  end

  defp valid?(_), do: false

  @doc "Saves the command sequence as a v1 scenario without replacing an existing file."
  @spec save(Path.t(), [Tenet.command()]) :: :ok | {:error, term()}
  def save(path, commands) do
    with {:ok, data} <- encode(commands) do
      tmp = path <> ".#{System.pid()}.#{System.unique_integer([:positive])}"
      publish(tmp, path, data)
    end
  end

  # The caller supplies :save_to and Tenet creates the temporary file beside it.
  # sobelow_skip ["Traversal.FileModule"]
  defp publish(tmp, path, data) do
    with {:ok, io} <- File.open(tmp, [:write, :exclusive, :binary]) do
      try do
        result = :file.write(io, data)
        closed = File.close(io)
        with :ok <- result, :ok <- closed, do: File.ln(tmp, path)
      after
        File.rm(tmp)
      end
    end
  end
end
