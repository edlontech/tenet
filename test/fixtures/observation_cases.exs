# Intentionally failing cases. Run only in the child VM launched by ex_unit_test.exs.
ExUnit.start(max_cases: 2, colors: [enabled: false])
{:ok, _} = Agent.start(fn -> nil end, name: Rendezvous)

defmodule QueueContract do
  use Tenet.Contract

  def initial_state, do: []
  def transition({:queued, id}, pending), do: [id | pending]
  def transition({:removed, id}, pending), do: List.delete(pending, id)

  precondition "remove pending only", {:removed, id}, pending do
    assert id in pending
  end
end

defmodule QueueEvents do
  @behaviour Tenet.Adapter
  import ExUnit.Callbacks

  def watch(label) do
    source = start_supervised!({Agent, fn -> nil end})
    handle = Tenet.observe({source, label}, using: __MODULE__, contract: QueueContract)
    {source, handle}
  end

  def attach({source, label}) do
    {:ok, collector} = Agent.start(fn -> [] end)
    Agent.update(source, fn nil -> collector end)
    {:ok, {source, collector, label}}
  end

  def publish(source, kind) do
    raw = %{kind: kind, id: 7, body: System.fetch_env!("TENET_FIXTURE_SECRET")}

    Agent.get(source, fn collector ->
      event = {raw.kind, raw.id}
      Agent.update(collector, &[event | &1])
    end)
  end

  def seal(source) do
    Agent.get(source, fn collector ->
      Agent.update(collector, &{:ok, Enum.reverse(&1)})
    end)
  end

  def drain({_source, collector, _label}) do
    Agent.get(collector, fn
      {:ok, _} = events -> events
      _ -> {:error, :source_lost}
    end)
  end

  def detach({source, collector, label}) do
    state =
      if Process.alive?(source) do
        Agent.update(source, fn ^collector -> nil end)
        :alive
      else
        :stopped
      end

    Agent.stop(collector)
    false = Process.alive?(collector)
    IO.puts("released #{label}: #{state}")
  end

  def overlap(label) do
    {source, _} = watch(label)
    rendezvous(:attached)
    publish(source, :queued)
    publish(source, :removed)
    if label == :faulty, do: publish(source, :removed)
    seal(source)
    rendezvous(:sealed)
  end

  defp rendezvous(phase) do
    caller = self()

    Agent.update(Rendezvous, fn
      nil ->
        {phase, caller}

      {^phase, peer} ->
        send(peer, phase)
        send(caller, phase)
        if phase == :sealed, do: IO.puts("overlap confirmed")
        nil
    end)

    receive do
      ^phase -> :ok
    after
      5_000 -> raise "missing peer at #{phase}"
    end
  end
end

defmodule Shutdown do
  use ExUnit.Case

  test "unsealed source" do
    {source, _} = QueueEvents.watch(:lost)
    QueueEvents.publish(source, :queued)
  end

  test "early finish unsubscribes before shutdown" do
    {source, handle} = QueueEvents.watch(:manual)
    QueueEvents.publish(source, :queued)
    QueueEvents.seal(source)
    assert Tenet.finish!(handle) == [{:queued, 7}]
    assert Agent.get(source, & &1) == nil
  end

  test "body failure" do
    QueueEvents.watch(:body)
    flunk("original body failure")
  end

  test "direct replay of the projected duplicate" do
    events = [{:queued, 7}, {:removed, 7}, {:removed, 7}]

    error =
      assert_raise ExUnit.AssertionError, fn -> Tenet.replay!(events, contract: QueueContract) end

    IO.puts("direct: " <> hd(String.split(error.message, "\n")))
  end
end

defmodule HealthySession do
  use ExUnit.Case, async: true
  test "valid removal", do: QueueEvents.overlap(:healthy)
end

defmodule FaultySession do
  use ExUnit.Case, async: true
  test "duplicate removal", do: QueueEvents.overlap(:faulty)
end
