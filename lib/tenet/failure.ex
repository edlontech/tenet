defmodule Tenet.Failure do
  @moduledoc false

  @hint_limit 2048
  @max_integer 9_007_199_254_740_991

  @doc "Raises an ExUnit failure for a violated rule, preserving its assertion and location."
  @spec raise_assertion!(map()) :: no_return()
  def raise_assertion!(failure) do
    assertion = Map.get(failure, :assertion, %ExUnit.AssertionError{})

    message =
      [
        "#{inspect(failure.contract)} · #{position(failure)} · #{failure.rule}",
        location(failure),
        if(is_binary(assertion.message), do: assertion.message),
        history(failure),
        replay_hint(failure),
        scenario(failure)
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n")

    raise ExUnit.AssertionError,
      message: message,
      expr: assertion.expr,
      left: evidence(assertion.left),
      right: evidence(assertion.right)
  end

  defp scenario(%{scenario: %{} = context}) do
    "Discovery: seed #{context.seed} · sample #{context.sample} · #{context.command_count} commands\n" <>
      save_status(context.save)
  end

  defp scenario(_), do: nil

  defp save_status(:disabled), do: "Command save not requested"
  defp save_status({:saved, path}), do: "Commands saved to #{inspect(path)}"

  defp save_status({:failed, reason}) when is_atom(reason),
    do: "Commands not saved: #{inspect(reason)}"

  defp save_status({:failed, _}), do: "Commands not saved"

  defp position(%{phase: :initial}), do: "initial state"
  defp position(%{phase: :completion, trace: []}), do: "completion after 0 events"

  defp position(%{phase: :completion, trace: trace}),
    do: "completion after event #{length(trace)}"

  defp position(%{phase: :event, index: index}), do: "event #{index}"
  defp position(%{phase: phase, index: index}), do: "#{phase} at event #{index}"

  defp location(%{location: {file, line}}), do: "#{file}:#{line}"
  defp location(_), do: nil

  defp history(%{phase: :initial}), do: nil

  defp history(%{trace: trace, index: index}) do
    last = index || length(trace)
    events = Enum.slice(trace, max(0, last - 5), min(5, last))
    "History: " <> Enum.map_join(events, " → ", &inspect(&1, limit: 12, printable_limit: 96))
  end

  # Assertion arguments and pins may include the whole contract state.
  defp evidence(value) when is_atom(value) or is_number(value), do: value

  defp evidence(values) when is_list(values) and length(values) <= 12 do
    if Enum.all?(values, &is_integer/1), do: values, else: :redacted
  end

  defp evidence(_), do: :redacted

  defp replay_hint(%{trace: trace, contract: contract, complete: complete}) do
    with events when is_binary(events) <- Enum.reduce_while(trace, "", &append_event/2),
         hint =
           "Replay: Tenet.replay!([#{events}], contract: #{inspect(contract, printable_limit: :infinity)}, complete: #{complete})",
         true <- byte_size(hint) <= @hint_limit do
      hint
    else
      _ -> "Replay: use the original fixture (nonportable or too large)"
    end
  end

  defp append_event(event, events) do
    if byte_size(events) < @hint_limit and portable?(event) do
      separator = if events == "", do: "", else: ", "
      {:cont, events <> separator <> inspect(event, limit: :infinity)}
    else
      {:halt, :omit}
    end
  end

  defp portable?(tag) when is_atom(tag), do: Atom.to_string(tag) =~ ~r/\A[a-z][a-z0-9_]*\z/

  defp portable?(event) when is_tuple(event) and tuple_size(event) in 2..@hint_limit do
    [tag | ids] = Tuple.to_list(event)
    is_atom(tag) and portable?(tag) and Enum.all?(ids, &(&1 in -@max_integer..@max_integer))
  end

  defp portable?(_), do: false
end
