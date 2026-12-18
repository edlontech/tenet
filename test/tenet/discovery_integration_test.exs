defmodule Tenet.DiscoveryIntegrationTest do
  use ExUnit.Case, async: false
  use Tenet

  defmodule Probe do
    @behaviour Tenet.Adapter
    def start(fault) do
      Agent.start(fn -> {0, fault, []} end, name: __MODULE__)
    end

    def events, do: Agent.get(__MODULE__, fn {_, _, xs} -> Enum.reverse(xs) end)

    def attach(:subject) do
      Agent.get_and_update(__MODULE__, fn {last, fault, xs} ->
        id = last + 1
        {{:ok, {id, fault}}, {id, fault, [{:attach, id} | xs]}}
      end)
    end

    def drain({id, :drain}) do
      record(:drain_failed, id)
      {:error, :lost}
    end

    def drain({id, fault}) do
      record(:drain, id)
      {:ok, [{id, fault}]}
    end

    def detach({id, :detach}) do
      record(:detach_failed, id)
      {:error, :failed}
    end

    def detach({id, _}), do: record(:detach, id)

    def record(tag, id),
      do: Agent.update(__MODULE__, fn {n, f, xs} -> {n, f, [{tag, id} | xs]} end)
  end

  defmodule ReplayProbe do
    use Tenet.Contract
    def initial_state, do: true

    def transition({id, fault}, _) do
      Probe.record(:replay, id)
      fault != :replay
    end

    invariant("replay accepted", ok, do: ok)
  end

  defp register, do: observe(:subject, using: Probe, contract: ReplayProbe)

  defp pair(check) do
    {:ok, pid} = Probe.start(nil)

    on_exit(fn ->
      try do
        check.(Probe.events())
      after
        Agent.stop(pid)
      end
    end)

    manual = register()
    automatic = register()
    refute manual == automatic
    assert Tenet.finish!(manual) == [{1, nil}]
  end

  defp mislabel(xs), do: List.replace_at(xs, -2, {:detach, 1})
  defp tags(xs), do: Enum.map(xs, &elem(&1, 0))
  defp detaches(xs), do: Enum.frequencies(for {:detach, id} <- xs, do: id)

  test "each registration detaches exactly once, including after test exit" do
    pair(fn xs ->
      assert_raise ExUnit.AssertionError, fn -> assert_balanced(mislabel(xs)) end
      assert_balanced(xs)
    end)
  end

  defp assert_balanced(xs), do: assert(detaches(xs) == %{1 => 1, 2 => 1})

  defp single(fault) do
    {:ok, pid} = Probe.start(fault)

    try do
      handle = register()

      case fault do
        nil -> Tenet.finish!(handle)
        :replay -> assert_raise ExUnit.AssertionError, fn -> Tenet.finish!(handle) end
        _ -> assert_raise RuntimeError, fn -> Tenet.finish!(handle) end
      end

      Probe.events()
    after
      Agent.stop(pid)
    end
  end

  @tag :quint
  test "only attribution changes in the injected fault" do
    frozen =
      Tenet.discover([single(nil)],
        identity: &elem(&1, 1),
        families: [:conservation],
        complete: true,
        assumptions: [:single]
      )

    balance = Enum.find(frozen.supported, &(&1.expression == "count(attach) = count(detach)"))
    assert balance.timing == :completion
    opts = [complete: true, only: [balance.key], assumptions: [:paired]]

    pair(fn xs ->
      injected = mislabel(xs)
      assert tags(injected) == tags(xs)
      assert detaches(injected) == %{1 => 2}

      assert %{status: :supported, findings: [%{counts: %{supported: 2}}]} =
               Tenet.challenge(frozen, [xs], opts)

      assert %{
               status: :contradicted,
               findings: [
                 %{counts: %{contradicted: 2}, witness: %{phase: :completion, event_count: 8}}
               ]
             } = Tenet.challenge(frozen, [injected], opts)

      assert %{status: :inconclusive} =
               Tenet.challenge(frozen, [injected], Keyword.delete(opts, :complete))
    end)
  end

  @tag :quint
  test "a replay attempt is distinct from its result in the single-handle model" do
    drain = tags(single(:drain))
    detach = tags(single(:detach))
    replay = tags(single(:replay))
    assert drain == [:attach, :drain_failed, :detach]
    assert detach == [:attach, :drain, :detach_failed]
    assert replay == [:attach, :drain, :detach, :replay]
    duplicate = List.insert_at(replay, 3, :detach)
    reordered = [:attach, :drain, :replay, :detach]

    check =
      Tenet.challenge(
        "test/fixtures/lifecycle.qnt",
        [drain, detach, replay, duplicate, reordered],
        complete: true
      )

    assert [
             %{status: :supported},
             %{status: :supported},
             %{status: :supported},
             %{status: :violation, witness: %{event: 4}},
             %{status: :violation, witness: %{event: 3}}
           ] = check.findings
  end
end
