defmodule Tenet.Exploration do
  @moduledoc false

  alias Tenet.Quint
  alias Tenet.Replay
  alias Tenet.Scenario

  @options [
    :model,
    :contract,
    :command,
    :run,
    :seed,
    :samples,
    :steps,
    :test,
    complete: false,
    save_to: nil
  ]

  @doc "Runs generated commands on fresh fixtures and checks each event trace against Quint."
  @spec explore!(keyword()) :: :ok
  def explore!(opts) do
    unless Keyword.keyword?(opts), do: raise(ArgumentError, "expected a keyword list")
    opts = Keyword.validate!(opts, @options)
    validate!(opts)
    model = Quint.prepare!(opts[:model])
    contract = Quint.prepare!(opts[:contract])
    target = destination!(opts[:save_to])
    inputs = Keyword.take(opts, [:seed, :samples, :steps, :command, :test])
    # One trace, bounded like the longest walk.
    inputs = if opts[:test], do: inputs ++ [samples: 1, steps: 1000], else: inputs

    Quint.Inputs.each!(model, inputs, fn commands, sample ->
      events = opts[:run].(commands)
      validate_capture!(events, sample)
      result = Quint.check(contract, events, opts[:complete])

      context = %{
        seed: opts[:seed],
        sample: sample,
        command_count: length(commands),
        save: save(result, target, commands)
      }

      Replay.finish_quint!(contract, events, opts[:complete], result, context)
    end)
  end

  defp validate!(opts) do
    for key <- [:command, :run] do
      unless is_function(opts[key], 1),
        do: raise(ArgumentError, "expected a unary function for #{inspect(key)}")
    end

    validate_budget!(opts[:test], opts[:samples], opts[:steps])

    unless is_integer(opts[:seed]) and opts[:seed] >= 0,
      do: raise(ArgumentError, "expected a nonnegative integer for :seed")

    unless is_boolean(opts[:complete]),
      do: raise(ArgumentError, "expected a boolean for :complete")
  end

  defp validate_budget!(nil, samples, steps) do
    unless samples in 1..1000, do: raise(ArgumentError, "expected 1..1000 for :samples")
    unless steps in 1..1000, do: raise(ArgumentError, "expected 1..1000 for :steps")
  end

  defp validate_budget!(test, nil, nil) do
    unless is_binary(test) and test =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/,
      do: raise(ArgumentError, "expected the name of a Quint run for :test")
  end

  defp validate_budget!(_, _, _),
    do: raise(ArgumentError, ":test replaces :samples and :steps")

  defp destination!(nil), do: nil

  defp destination!(path) do
    unless is_binary(path) and path != "" and not String.contains?(path, "\0"),
      do: raise(ArgumentError, "expected a file path for :save_to")

    path = Path.expand(path)
    unless File.dir?(Path.dirname(path)), do: raise(ArgumentError, "missing parent for :save_to")
    path
  end

  defp validate_capture!(events, _) when length(events) in 1..1000, do: :ok

  defp validate_capture!(_, sample),
    do: raise("invalid capture at sample #{sample}: expected 1..1000 events")

  defp save({:violation, _, _}, path, commands) when is_binary(path) do
    case Scenario.save(path, commands) do
      :ok -> {:saved, path}
      {:error, reason} -> {:failed, reason}
    end
  end

  defp save(_, _, _), do: :disabled
end
