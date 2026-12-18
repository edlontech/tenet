defmodule Tenet.ReproductionIntegrationTest do
  use ExUnit.Case, async: false
  alias Tenet.ModelChecking.Report
  @moduletag :quint
  @moduletag :tmp_dir
  @lifecycle "test/fixtures/lifecycle.qnt"

  defmodule Recorder do
    @behaviour Tenet.Adapter
    @impl true
    def attach(pid) do
      Agent.update(pid, &[:attach | &1])
      {:ok, pid}
    end

    @impl true
    def drain(pid) do
      Agent.update(pid, &[:drain_failed | &1])
      {:error, :synthetic_failure}
    end

    @impl true
    def detach(pid), do: Agent.update(pid, &[:detach | &1])
  end

  defp observe([["observe", 1], ["finish"]], mode) do
    {:ok, pid} = Agent.start_link(fn -> [] end)

    try do
      case mode do
        :actual ->
          handle = Tenet.observe(pid, using: Recorder, contract: @lifecycle)
          assert_raise RuntimeError, ~r/drain failed/, fn -> Tenet.finish!(handle) end

        :synthetic_omission ->
          {:ok, ^pid} = Recorder.attach(pid)
          {:error, _} = Recorder.drain(pid)
      end

      Agent.get(pid, &Enum.reverse/1)
    after
      Agent.stop(pid)
    end
  end

  defp reproduce(dir, run, contract, complete, predicate) do
    path = Path.join(dir, "input.json")
    File.write!(path, JSON.encode!(%{vars: ["drainFailed"], states: [%{drainFailed: true}]}))

    Tenet.reproduce({:itf, path},
      target: "failed drain",
      commands: fn %{states: [%{"drainFailed" => true}]} ->
        {:ok, [["observe", 1], ["finish"]]}
      end,
      run: run,
      contract: contract,
      complete: complete,
      reached?: predicate
    )
    |> Report.public()
  end

  test "missing detach needs a certified boundary", %{tmp_dir: dir} do
    for {mode, complete, verdict} <- [
          {:synthetic_omission, false, :satisfied_so_far},
          {:synthetic_omission, true, :violation},
          {:actual, true, :satisfied}
        ] do
      expected =
        if mode == :actual, do: [:attach, :drain_failed, :detach], else: [:attach, :drain_failed]

      result = reproduce(dir, &observe(&1, mode), @lifecycle, complete, &(&1 == expected))
      assert %{status: :completed, scenario: :reached, contract: ^verdict} = result

      if verdict == :violation,
        do:
          assert(
            %{rule: "detach required", phase: :completion, position: nil, event_count: 2} = result
          )
    end
  end

  test "one judge cannot overwrite another", %{tmp_dir: dir} do
    model = Path.join(dir, "checker.qnt")

    File.write!(model, """
    module checker {
      pure def tenet(es: List[(str,List[int])], complete: bool): (int,str) =
        if (es.head()._1 == "initial") (-1,"other initial rule")
        else if (es.head()._1 == "unknown") (-3,"tenet:inconclusive")
        else if (es.head()._1 == "invalid") (-2,"tenet:invalid_model")
        else if (es.head()._1 == "bad") (999,"private output")
        else if (es.head()._1 == "normal") (0,"")
        else (1,"other event rule")
    }
    """)

    for {event, predicate, scenario, contract, status} <- [
          {:initial, true, :reached, :violation, :completed},
          {:normal, false, :not_reached, :satisfied_so_far, :completed},
          {:unknown, :inconclusive, :inconclusive, :inconclusive, :completed},
          {:invalid, true, :reached, :invalid_model, :error},
          {:bad, true, :reached, :error, :error},
          {:other, true, :reached, :violation, :completed},
          {:other, :oops, :error, :violation, :error}
        ] do
      result = reproduce(dir, fn _ -> [event] end, model, false, fn _ -> predicate end)

      assert %{status: ^status, contract: ^contract, scenario: ^scenario, completion: :prefix} =
               result

      if event == :initial,
        do: assert(%{rule: "other initial rule", phase: :initial, position: nil} = result)

      if event == :other,
        do: assert(%{rule: "other event rule", phase: :event, position: 1} = result)

      refute JSON.encode!(result) =~ "private output"
    end
  end
end
