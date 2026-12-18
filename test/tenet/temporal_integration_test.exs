defmodule Tenet.TemporalIntegrationTest do
  use ExUnit.Case, async: false
  alias Tenet.ModelChecking.Trace
  @moduletag :tmp_dir
  @model "test/fixtures/handoff.qnt"
  @checker "test/fixtures/deadline.qnt"

  defmodule Adapter do
    @behaviour Tenet.Adapter
    @impl true
    def attach(token), do: {:ok, token}
    @impl true
    def drain(_), do: {:ok, [:captured]}
    @impl true
    def detach({pid, ref}) do
      send(pid, {:detached, ref})
      :ok
    end
  end

  defmodule Deadline do
    use Tenet.Contract
    def initial_state, do: 0
    def transition(:rejected, n), do: n + 1
    def transition(_, n), do: n
    invariant("finish by attempt ten", n, do: n < 10)
  end

  defp translate(%{states: states, loop_start: index}) do
    send(self(), {:loop, index})
    pairs = states |> Enum.map(& &1["phase"]) |> Enum.chunk_every(2, 1, :discard)

    Enum.reduce_while(pairs, [], fn
      ["Fresh", "Ready"], [] -> {:cont, [["register"]]}
      ["Ready", "Dispatched"], acc -> {:cont, [["offer"] | acc]}
      ["Dispatched", "Ready"], acc -> {:cont, acc}
      _, _ -> {:halt, :uncontrollable}
    end)
    |> case do
      :uncontrollable -> {:error, :uncontrollable_transition}
      acc -> {:ok, Enum.reverse(acc)}
    end
  end

  defp run([["register"] | offers], every, owner) do
    true = Enum.all?(offers, &(&1 == ["offer"]))
    ref = make_ref()
    handle = Tenet.observe({self(), ref}, using: Adapter, contract: Deadline)

    try do
      snapshot =
        Enum.map(Enum.with_index(offers, 1), fn {_, i} ->
          cond do
            rem(i, every) != 0 ->
              :skipped

            is_integer(owner) and div(i, every) > owner ->
              :skipped

            div(i, every) == owner ->
              [:captured] = Tenet.finish!(handle)
              :finished

            true ->
              Task.async(fn ->
                assert_raise ArgumentError, ~r/foreign/, fn -> Tenet.finish!(handle) end
              end)
              |> Task.await()

              :rejected
          end
        end)

      send(self(), {:window, Enum.count(snapshot, &(&1 != :skipped)), :finished in snapshot})
      snapshot
    after
      cleanup(handle, ref)
    end
  end

  defp cleanup(handle, ref) do
    receive do
      {:detached, ^ref} -> :ok
    after
      0 ->
        Tenet.finish!(handle)
        assert_received {:detached, ^ref}
    end

    refute_received {:detached, ^ref}
  end

  defp replay(source, cycles, checker, every, owner) do
    Tenet.reproduce(source,
      commands: &translate/1,
      run: &run(&1, every, owner),
      cycles: cycles,
      contract: checker,
      reached?: &(:rejected in &1)
    )
  end

  test "equal states do not imply equal offers", %{tmp_dir: dir} do
    path = Path.join(dir, "input")
    states = for name <- ~w(Fresh Ready Dispatched), do: %{phase: name}

    for i <- [1, 2] do
      File.write!(path, JSON.encode!(%{vars: ["phase"], states: states, loop: i}))

      result =
        Tenet.reproduce({:itf, path},
          target: "retry",
          cycles: 20,
          commands: &translate/1,
          run: &run(&1, 1, :never),
          contract: Deadline,
          reached?: &(:rejected in &1)
        )

      assert_received {:loop, ^i}

      if i == 1 do
        assert %{status: :completed, command_count: 21, contract: :violation} = result
        assert_received {:window, 20, false}
      else
        assert result.status == :not_executable
        refute_received {:window, _, _}
      end
    end
  end

  test "the same v1 offers separate turns ten and eleven without Quint", %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    file = Path.join(dir, "commands.json")

    File.write!(
      file,
      JSON.encode!(%{version: 1, commands: [["register"] | List.duplicate(["offer"], 20)]})
    )

    commands = Tenet.load_commands!(file)

    assert_raise ExUnit.AssertionError, ~r/finish by attempt ten/, fn ->
      Tenet.replay!(run(commands, 1, 11), contract: Deadline)
    end

    assert :ok == Tenet.replay!(run(commands, 1, 10), contract: Deadline)
  end

  defp verify(property, step, extra \\ []) do
    Tenet.verify(
      @model,
      [backend: :veil, step: step, temporal: property, assumptions: [:no_permanent_pause]] ++
        extra
    )
  end

  @tag :quint
  @tag timeout: 1_800_000
  test "retry and stutter are different executions", %{tmp_dir: dir} do
    assert %{status: :checked, scope: :finite_instance} = verify("servedFinish", "owner")

    for step <- ["owner", "step"] do
      assert %{status: :counterexample, trace: %{kind: :cycle}} = verify("eventualFinish", step)
    end

    path = Path.join(dir, "retry.itf.json")

    assert %{status: :counterexample, save: :saved, trace: %{loop_start: i}} =
             verify("servedFinish", "step", save_to: path)

    assert {:ok, %{"loop" => ^i}} = Trace.load(path)

    assert %{temporal: %{loop_start: ^i}, scenario: :reached} =
             replay({:itf, path}, 2, Deadline, 1, :never)

    assert_received {:loop, ^i}
  end

  @tag :quint
  @tag timeout: 1_800_000
  test "twenty offers can mean six eligible attempts" do
    assert %{status: :counterexample} = report = verify("servedFinish", "step")

    for {offers, every, owner, eligible, outcome} <- [
          {1, 1, :never, 1, :inconclusive},
          {9, 1, :never, 9, :inconclusive},
          {10, 1, :never, 10, :violation},
          {20, 1, :never, 20, :violation},
          {20, 3, :never, 6, :inconclusive},
          {20, 1, 1, 1, :satisfied_so_far},
          {20, 1, 10, 10, :satisfied_so_far},
          {20, 1, 11, 11, :violation},
          {20, 2, 10, 10, :satisfied_so_far},
          {20, 2, :never, 10, :violation}
        ],
        checker <- [Deadline, @checker] do
      result = replay(report, offers, checker, every, owner)
      assert %{status: :completed, temporal: %{liveness: :inconclusive}} = result
      assert result.command_count == offers + 1
      done = owner != :never
      assert_received {:window, ^eligible, ^done}

      expected =
        if checker == Deadline and outcome == :inconclusive, do: :satisfied_so_far, else: outcome

      assert result.contract == expected
      if outcome == :violation, do: assert(result.position == every * 10)
    end
  end
end
