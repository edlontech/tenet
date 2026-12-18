defmodule Tenet.RecoveryFixture do
  @moduledoc false

  defmodule Contract do
    @moduledoc false
    use Tenet.Contract
    def initial_state, do: %{effects: %{}, ack: false}

    def transition({:committed, id}, state),
      do: %{state | effects: Map.update(state.effects, id, 1, &(&1 + 1))}

    def transition({:ack, 1}, state), do: %{state | ack: true}
    def transition(_, state), do: state

    invariant("at most one effect per job", state,
      do: Enum.all?(state.effects, fn {_, n} -> n <= 1 end)
    )

    completion("acknowledged", state, do: state.ack)
  end

  @spec run([Tenet.command()], :clean | :faulty) :: Tenet.trace()
  def run(commands, policy) when policy in [:clean, :faulty] do
    unless commands in [
             [["submit", 1]],
             [["submit", 1], ["lose_ack", 1], ["crash"], ["retry", 1]]
           ] do
      raise ArgumentError, "invalid job sequence"
    end

    {history, _} = Enum.map_reduce(commands, %{durable: [], cache: []}, &execute(&1, &2, policy))
    List.flatten(history) ++ [{:ack, 1}]
  end

  defp execute(["submit", id], state, _), do: commit(id, state)
  defp execute(["lose_ack", id], %{durable: [id]} = state, _), do: {{:lost, id}, state}
  defp execute(["crash"], state, _), do: {:crashed, %{state | cache: []}}

  defp execute(["retry", id], state, policy) do
    seen = if policy == :clean, do: state.durable, else: state.cache
    {event, next} = if id in seen, do: {{:suppressed, id}, state}, else: commit(id, state)
    {[{:retried, id}, event], next}
  end

  defp commit(id, state),
    do: {{:committed, id}, %{durable: [id | state.durable], cache: [id | state.cache]}}

  @spec recovered_after_commit?(Tenet.trace()) :: boolean() | :inconclusive
  def recovered_after_commit?([{:committed, id}, {:lost, id}, :crashed, {:retried, id} | _]),
    do: true

  def recovered_after_commit?([{:committed, id}, {:ack, id}]), do: false
  def recovered_after_commit?(_), do: :inconclusive
end
