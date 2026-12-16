# One intentionally failing case. Run only in the child VM launched by quint_test.exs.
ExUnit.start(max_cases: 2, colors: [enabled: false])
{:ok, _} = Agent.start(fn -> nil end, name: Rendezvous)

defmodule Recorded do
  @moduledoc "Hands back an already projected trace and leaves the check to ExUnit cleanup."
  @behaviour Tenet.Adapter

  def attach(events), do: {:ok, events}
  def drain(events), do: {:ok, events}
  def detach(_), do: :ok

  def overlap(events) do
    Tenet.observe(events, using: __MODULE__, contract: "test/fixtures/queue.qnt")
    caller = self()

    Agent.update(Rendezvous, fn
      nil ->
        caller

      peer ->
        send(peer, :attached)
        send(caller, :attached)
        IO.puts("overlap confirmed")
        nil
    end)

    receive do
      # The relative path no longer resolves when cleanup asks for the verdict.
      :attached -> File.cd!(System.tmp_dir!())
    after
      5_000 -> raise "missing peer"
    end
  end
end

defmodule Healthy do
  use ExUnit.Case, async: true
  test "valid removal", do: Recorded.overlap([{:queued, 7}, {:removed, 7}])
end

defmodule Faulty do
  use ExUnit.Case, async: true

  test "duplicate removal" do
    Recorded.overlap([{:queued, 7}, {:removed, 7}, {:removed, 7}, {:queued, 8}])
  end
end
