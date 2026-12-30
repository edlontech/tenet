defmodule Tenet.Assertions do
  @moduledoc """
  ExUnit assertions for finite lists of events in chronological order.

  Patterns use Elixir's `match?/2` semantics. Pin values from the test with `^`.
  These assertions check the supplied events, not the test process's mailbox.
  """

  @doc """
  Checks that a nonempty literal list of patterns matches in order.

  Each pattern consumes a distinct event. Gaps are allowed. On failure, reports
  the first missing pattern and the last matched position, counting from 1.

      assert_order events, [{:queued, ^prompt_id}, {:started, ^prompt_id}]
  """
  defmacro assert_order(events, patterns) do
    unless is_list(patterns) and patterns != [] do
      raise ArgumentError, "assert_order expects a nonempty literal list of patterns"
    end

    quote do
      unquote(__MODULE__).__assert__(
        unquote(events),
        :order,
        unquote(Enum.map(patterns, &matcher/1))
      )
    end
  end

  @doc """
  Returns `:ok` if no event matches `pattern`, otherwise reports the first match.

      assert_never events, {:removed, ^prompt_id}
  """
  defmacro assert_never(events, pattern) do
    quote do
      unquote(__MODULE__).__assert__(unquote(events), :never, unquote(matcher(pattern)))
    end
  end

  @doc """
  Checks that `:rule` is the first check of a native `:contract` to fail on the events.

  Keep one rejected trace per rule, so a contract that accepts everything
  cannot pass. Takes `complete:` as `Tenet.replay!/2` does. A contract error
  raises as it does there, and a passing trace or another rule failing first
  fails the assertion.

      assert_violation [{:removed, 7}], contract: QueueContract, rule: "only pending prompts can be removed"
  """
  @spec assert_violation(Tenet.trace(), keyword()) :: :ok
  def assert_violation(events, opts) when is_list(events) do
    {rule, opts} = opts |> Keyword.validate!([:contract, :rule, :complete]) |> Keyword.pop(:rule)
    {contract, complete, _} = Tenet.Replay.prepare!(opts)

    unless is_atom(contract) and List.keymember?(contract.__tenet_checks__(), rule, 1) do
      raise ArgumentError, "expected :rule to name a check of a native Tenet.Contract"
    end

    case Tenet.Replay.first_violation(events, contract, complete) do
      {:violation, ^rule, _, _} ->
        :ok

      {:violation, other, phase, index} ->
        where = if index, do: "event #{index}", else: phase

        ExUnit.Assertions.flunk(
          "Expected #{inspect(rule)} to fail, but #{inspect(other)} failed first (#{where})"
        )

      :ok ->
        ExUnit.Assertions.flunk("Expected #{inspect(rule)} to fail, but the trace passed")
    end
  end

  defp matcher(pattern) do
    quote do
      {unquote(Macro.to_string(pattern)), fn event -> match?(unquote(pattern), event) end}
    end
  end

  @typep matcher :: {String.t(), (term() -> boolean())}

  @doc false
  @spec __assert__(Tenet.trace(), :order, [matcher()]) :: :ok
  @spec __assert__(Tenet.trace(), :never, matcher()) :: :ok
  def __assert__(events, _, _) when not is_list(events),
    do: raise(ArgumentError, "expected a list of events")

  def __assert__(events, :order, matchers), do: scan(events, matchers, 1, nil)

  def __assert__(events, :never, {name, matches?}) do
    case Enum.find_index(events, matches?) do
      nil -> :ok
      index -> ExUnit.Assertions.flunk("Unexpected #{name} at event #{index + 1}")
    end
  end

  defp scan(_events, [], _position, _last), do: :ok

  defp scan([], [{name, _} | _], _position, last) do
    progress = if last, do: "last match at event #{last}", else: "nothing matched"
    ExUnit.Assertions.flunk("Missing pattern #{name}; #{progress}")
  end

  defp scan([event | events], [{_, matches?} | rest] = matchers, position, last) do
    if matches?.(event) do
      scan(events, rest, position + 1, position)
    else
      scan(events, matchers, position + 1, last)
    end
  end
end
