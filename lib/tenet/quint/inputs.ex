defmodule Tenet.Quint.Inputs do
  @moduledoc false

  alias Tenet.Quint.CLI
  alias Tenet.Scenario

  @limit 8 * 1024 * 1024

  @doc "Generates one corpus, then delivers whole command lists in sample order."
  @spec each!(Path.t(), keyword(), ([Tenet.command()], non_neg_integer() -> :ok)) :: :ok
  def each!(model, opts, check) do
    fold_states!(model, opts, :ok, fn [_init | states], sample, _ ->
      check.(translate!(states, sample, opts[:command]), sample)
      :ok
    end)
  end

  @doc """
  Folds complete walks in sample order, including the initial state.
  A named `test:` run is one walk, whose first state is not checked for `init`.
  """
  @spec fold_states!(Path.t(), keyword(), acc, ([map()], non_neg_integer(), acc -> acc)) :: acc
        when acc: term()
  # Tenet generates the directory name and only cleans up a directory it created.
  # sobelow_skip ["Traversal.FileModule"]
  def fold_states!(model, opts, initial, fold) do
    dir =
      Path.join(System.tmp_dir!(), "tenet-#{System.pid()}-#{System.unique_integer([:positive])}")

    File.mkdir!(dir)

    try do
      File.chmod!(dir, 0o700)
      generate!(model, dir, Keyword.take(opts, [:seed, :samples, :steps, :test]))

      paths =
        for i <- 0..(opts[:samples] - 1) do
          path = Path.join(dir, "walk_#{i}.itf.json")
          unless File.regular?(path), do: raise("Quint generation failed: missing sample #{i}")
          {path, i}
        end

      Enum.reduce(paths, initial, fn {path, sample}, acc ->
        fold.(read!(path, sample, opts[:steps], opts[:test]), sample, acc)
      end)
    after
      File.rm_rf(dir)
    end
  end

  defp generate!(model, dir, opts) do
    case CLI.generate(model, dir, opts) do
      :ok -> :ok
      {:error, {:quint, diagnostic}} -> raise "Quint generation failed:\n" <> diagnostic
      {:error, reason} -> raise "Quint generation failed: #{inspect(reason)}"
    end
  end

  # Tenet names each walk by sample number inside its private temporary directory.
  # sobelow_skip ["Traversal.FileModule"]
  defp read!(path, sample, steps, test) do
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    read = File.open(path, [:read, :binary], &IO.binread(&1, @limit + 1))

    with {:ok, data} when is_binary(data) and byte_size(data) <= @limit <- read,
         {:ok, %{"#meta" => %{"status" => "ok"}, "states" => [init | states]}}
         when length(states) in 1..steps//1 <- JSON.decode(data),
         true <- test != nil or match?(%{"mbt::actionTaken" => "init"}, init),
         true <- Enum.all?([init | states], &is_map/1) do
      [init | states]
    else
      _ -> raise "invalid Quint ITF at sample #{sample}"
    end
  end

  defp translate!(states, sample, command) do
    commands =
      Enum.with_index(states, fn state, index ->
        translate_step!(state, command, sample, index + 1)
      end)

    case Scenario.encode(commands) do
      {:ok, _} -> commands
      {:error, reason} -> raise "translation failed at sample #{sample}: #{inspect(reason)}"
    end
  end

  defp translate_step!(state, command, sample, step) do
    input = command.(state)

    case Scenario.encode([input]) do
      {:ok, _} -> input
      {:error, _} -> raise "translation failed at sample #{sample}, step #{step}"
    end
  rescue
    # Not reraise: the original message and stacktrace arguments can carry ITF data.
    # credo:disable-for-next-line Credo.Check.Warning.RaiseInsideRescue
    _ -> raise "translation failed at sample #{sample}, step #{step}" <> hint(state)
  end

  defp hint(%{"mbt::actionTaken" => ""}), do: ": anonymous action, name it in the model"
  defp hint(_), do: ""
end
