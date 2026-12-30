defmodule Tenet.ObservationTest do
  use ExUnit.Case, async: true
  use Tenet

  defmodule Session do
    use Tenet.Contract

    def initial_state, do: :active
    def transition(:cancel, _), do: :cancelled
    def transition(:publish, state), do: state
    precondition("publish only when active", :publish, state, do: state == :active)
    completion("cancelled", state, do: state == :cancelled)
  end

  defmodule Probe do
    @behaviour Tenet.Adapter

    def attach(:unavailable), do: {:error, :unavailable}

    def attach(subject) do
      agent = elem(subject, 0)
      Agent.update(agent, &[:attached | &1])
      {:ok, subject}
    end

    def drain({agent, action, _}) do
      Agent.update(agent, &[:drained | &1])
      action.()
    end

    def drain({agent, events}) do
      Agent.update(agent, &[:drained | &1])
      {:ok, events}
    end

    def detach({agent, _, result}) do
      Agent.update(agent, &[:detached | &1])
      result
    end

    def detach({agent, _}) do
      Agent.update(agent, &[:detached | &1])
    end
  end

  @options [using: Probe, contract: Session]

  setup_all do
    {:ok, log} = Agent.start_link(fn -> [] end)
    assert_raise ArgumentError, ~r/setup_all/, fn -> observe({log, [:cancel]}, @options) end
    :ok = Agent.stop(log)
  end

  test "invalid options and non-test processes never attach" do
    log = start_supervised!({Agent, fn -> [] end})
    subject = {log, [:cancel]}

    for options <- [
          nil,
          [:using],
          [contract: Session],
          [using: Probe],
          [using: Map, contract: Session],
          [using: Probe, contract: Map],
          [using: Probe, contract: "model.qnt"],
          [complete: nil] ++ @options,
          [unknown: true] ++ @options,
          [using: Probe] ++ @options,
          [contract: Session] ++ @options,
          [complete: true, complete: false] ++ @options
        ] do
      assert_raise ArgumentError, fn -> observe(subject, options) end
    end

    Task.await(
      Task.async(fn -> assert_raise ArgumentError, fn -> observe(subject, @options) end end)
    )

    assert Agent.get(log, & &1) == []
  end

  test "a capture must exercise the named precondition" do
    log = start_supervised!({Agent, fn -> [] end})
    options = [exercises: ["publish only when active"]] ++ @options

    assert Tenet.finish!(observe({log, [:publish]}, options)) == [:publish]

    assert_raise ExUnit.AssertionError, ~r/no event matched/, fn ->
      Tenet.finish!(observe({log, [:cancel]}, options))
    end
  end

  test "failed finish consumes the handle" do
    {:ok, log} = Agent.start(fn -> [] end)

    on_exit(fn ->
      assert Agent.get(log, &Enum.reverse/1) == [:attached, :drained, :detached]
      Agent.stop(log)
    end)

    watch = observe({log, [:cancel, :publish]}, @options)
    Task.await(Task.async(fn -> assert_raise ArgumentError, fn -> Tenet.finish!(watch) end end))
    error = assert_raise ExUnit.AssertionError, fn -> Tenet.finish!(watch) end
    assert error.message =~ "precondition at event 2"

    for invalid <- [watch, make_ref(), :other] do
      assert_raise ArgumentError, fn -> Tenet.finish!(invalid) end
    end
  end

  test "automatic cleanup uses independent registrations for the same subject" do
    {:ok, log} = Agent.start(fn -> [] end)

    on_exit(fn ->
      assert Agent.get(log, &Enum.reverse/1) == [
               :attached,
               :attached,
               :drained,
               :detached,
               :drained,
               :detached
             ]

      Agent.stop(log)
    end)

    observe({log, [:cancel]}, @options)
    observe({log, [:cancel]}, @options)
  end

  test "drain errors take precedence" do
    log = start_supervised!({Agent, fn -> [] end})
    assert_raise RuntimeError, ~r/attach.*unavailable/, fn -> observe(:unavailable, @options) end

    for {drain, cleanup, expected} <- [
          {fn -> {:error, :source_lost} end, {:error, :unsubscribe},
           ~r/drain.*source_lost.*detach.*unsubscribe/},
          {fn -> {:error, :ambiguous_order} end, :ok, ~r/drain.*ambiguous_order/},
          {fn -> exit(:interrupted) end, :ok, ~r/drain.*interrupted/},
          {fn -> raise "secret state" end, :ok, ~r/drain.*RuntimeError/},
          {fn -> {:ok, [:cancel, :publish]} end, {:error, :broken}, ~r/detach.*broken/},
          {fn -> {:ok, [:cancel | :invalid]} end, :ok, ~r/drain.*list/},
          {fn -> :ok end, :ok, ~r/drain.*invalid/}
        ] do
      handle = observe({log, drain, cleanup}, @options)
      error = assert_raise RuntimeError, expected, fn -> Tenet.finish!(handle) end
      refute error.message =~ "secret state"
      assert Agent.get_and_update(log, &{&1, []}) == [:detached, :drained, :attached]
    end
  end

  test "adapter worker death cannot bypass cleanup" do
    log = start_supervised!({Agent, fn -> [] end})
    handle = observe({log, fn -> Process.exit(self(), :kill) end, :ok}, @options)
    assert_raise RuntimeError, ~r/drain.*worker exited/, fn -> Tenet.finish!(handle) end
    assert Agent.get(log, & &1) == [:detached, :drained, :attached]
  end

  test "a timed out drain is stopped before detach" do
    owner = self()
    log = start_supervised!({Agent, fn -> [] end})

    blocked = fn ->
      send(owner, {:drain_pid, self()})

      receive do
        :release -> {:ok, [:cancel]}
      after
        5_500 -> {:ok, [:cancel]}
      end
    end

    handle = observe({log, blocked, :ok}, @options)
    assert_raise RuntimeError, ~r/drain.*timeout/, fn -> Tenet.finish!(handle) end
    assert_received {:drain_pid, pid}
    refute Process.alive?(pid)
    assert Agent.get(log, & &1) == [:detached, :drained, :attached]
  end

  test "capture does not drop events" do
    log = start_supervised!({Agent, fn -> [] end})
    events = List.duplicate(:publish, 1_000)
    assert Tenet.finish!(observe({log, events}, @options)) == events

    for {invalid, reason} <- [{[], ~r/empty/}, {[:cancel | events], ~r/overflow/}] do
      handle = observe({log, invalid}, @options)
      assert_raise RuntimeError, reason, fn -> Tenet.finish!(handle) end
    end

    incomplete = observe({log, [:publish]}, [complete: true] ++ @options)

    assert_raise ExUnit.AssertionError, ~r/completion after event 1/, fn ->
      Tenet.finish!(incomplete)
    end
  end

  test "ready before returning" do
    log = start_supervised!({Agent, fn -> [] end})
    subject = {log, [:publish, :cancel]}
    send(self(), :untouched)
    first = observe(subject, @options)
    assert is_reference(first)
    assert Agent.get(log, & &1) == [:attached]
    second = Tenet.observe(subject, @options)
    assert second != first
    events = Tenet.finish!(first)
    assert events == [:publish, :cancel]
    assert_order(events, [:publish, :cancel])
    assert_never(events, :late)
    assert :ok = Tenet.replay!(events, contract: Session)
    assert Tenet.finish!(second) == events
    assert_received :untouched
  end
end
