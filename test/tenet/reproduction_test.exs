defmodule Tenet.ReproductionTest do
  use ExUnit.Case, async: true
  alias Tenet.ModelChecking.Report
  alias Tenet.RecoveryFixture, as: Fixture
  @moduletag :tmp_dir
  @commands [["submit", 1], ["lose_ack", 1], ["crash"], ["retry", 1]]
  @data %{"vars" => ["stage"], "states" => [%{"stage" => "initial"}]}
  @source Report.model(
            %{kind: :witness, status: :reached, query: %{type: :observation, label: "recovery"}},
            @data
          )

  defp opts(overrides \\ []) do
    Keyword.merge(
      [
        commands: fn _ -> {:ok, @commands} end,
        run: &Fixture.run(&1, :clean),
        contract: Fixture.Contract,
        reached?: &Fixture.recovered_after_commit?/1
      ],
      overrides
    )
  end

  test "imported metadata has no authority", %{tmp_dir: dir} do
    path = Path.join(dir, "input")

    for invalid <- [~s|{"vars":[],"vars":[],"states":[{}]}|, "[", JSON.encode!(%{})] do
      File.write!(path, invalid)
      assert Tenet.reproduce({:itf, path}, opts(target: "x")).status == :error
    end

    File.write!(path, JSON.encode!(@data))
    assert Tenet.reproduce(path, opts()).status == :error
    assert Tenet.reproduce({:itf, path}, opts()).status == :error

    assert %{status: :completed, source: :itf, backend: :unknown, scope: :unknown} =
             Tenet.reproduce({:itf, path}, opts(target: "test"))

    info = %{
      version: 1,
      query: %{label: "other"},
      status: "checked",
      run: "never",
      model: "/secret",
      quint: ["--out=bad"]
    }

    File.write!(path, JSON.encode!(Map.put(@data, "#meta", %{tenet: info})))
    result = Tenet.reproduce({:itf, path}, opts(target: "test"))
    assert %{target: "test", artifact_target: "other", scenario: :reached, source: :itf} = result
    refute JSON.encode!(result) =~ "secret"
  end

  test "malformed report assumptions fail before capture" do
    source = %{@source | assumptions: ["fair" | :bad]}
    assert %{status: :error, completion: :not_run} = Tenet.reproduce(source, opts())
  end

  test "in-memory evidence must still be JSON data" do
    for invalid <- [~D[2026-12-18], ["value" | :bad_tail]] do
      data = Map.put(@data, "#meta", %{"extra" => invalid})

      assert %{status: :error, stage: :trace, completion: :not_run} =
               Tenet.reproduce(%{@source | private: data}, opts())
    end
  end

  test "reject before fixture startup" do
    run = fn _ -> send(self(), :started) end

    for overrides <- [
          [contract: String],
          [run: fn -> [] end],
          [cycles: 1],
          [complete: nil],
          [commands: nil],
          [reached?: 1],
          [contract: nil],
          [unknown: true]
        ] do
      assert Tenet.reproduce(@source, opts(Keyword.put_new(overrides, :run, run))).status ==
               :error
    end

    for source <- [Report.public(@source), %{@source | status: :not_reached}] do
      assert Tenet.reproduce(source, opts(run: run)).status == :not_executable
    end

    for result <- [{:ok, []}, {:error, :uncontrollable_transition}] do
      assert Tenet.reproduce(@source, opts(commands: fn _ -> result end, run: run)).status ==
               :not_executable
    end

    for commands <- [
          [["Tag"]],
          [["a", 9_007_199_254_740_992]],
          List.duplicate(["a"], 1001),
          [[String.duplicate("a", 65536)]]
        ] do
      assert Tenet.reproduce(@source, opts(commands: fn _ -> {:ok, commands} end, run: run)).status ==
               :error
    end

    assert Tenet.reproduce(%{@source | private: %{}}, opts(run: run)).status == :error
    refute_received :started
  end

  test "loops need a budget before translation" do
    source = %{@source | private: Map.put(@data, "loop", 0)}

    translate = fn trace ->
      send(self(), {:translated, length(trace.states)})
      {:ok, @commands}
    end

    assert Tenet.reproduce(source, opts(commands: translate)).status == :error
    refute_received {:translated, _}

    assert %{temporal: %{loop_start: 0, requested_cycles: 2, liveness: :inconclusive}} =
             Tenet.reproduce(source, opts(commands: translate, cycles: 2))

    assert_received {:translated, 3}
    refute_received {:translated, _}
  end

  test "one fresh history can support independent judgments" do
    clean = Fixture.run(@commands, :clean)

    for {events, complete, scenario, contract} <- [
          {clean, true, :reached, :satisfied},
          {Enum.take(clean, 4), false, :reached, :satisfied_so_far},
          {Fixture.run(@commands, :faulty), true, :reached, :violation},
          {Fixture.run([["submit", 1]], :clean), true, :not_reached, :satisfied},
          {[{:committed, 1}, {:committed, 1}], false, :inconclusive, :violation}
        ] do
      owner = self()

      run = fn @commands ->
        send(owner, {:ran, self()})
        events
      end

      assert %{status: :completed, scenario: ^scenario, contract: ^contract} =
               Tenet.reproduce(@source, opts(run: run, complete: complete))

      assert_received {:ran, ^owner}
      refute_received {:ran, _}
    end

    for bad <- [[], List.duplicate(:a, 1001), {:error, :partial}] do
      assert %{status: :error, contract: :not_run, scenario: :not_run, completion: :not_run} =
               Tenet.reproduce(@source, opts(run: fn _ -> bad end))
    end
  end

  test "the event index is not a command index", %{tmp_dir: dir} do
    path = Path.join(dir, "commands.json")
    assert Tenet.reproduce(@source, opts(save_to: path)).save == :no_artifact
    fail = opts(run: &Fixture.run(&1, :faulty), save_to: path)
    error = Tenet.reproduce(@source, Keyword.put(fail, :reached?, fn _ -> raise "secret" end))

    assert %{
             status: :error,
             scenario: :error,
             contract: :violation,
             completion: :prefix,
             save: :no_artifact
           } = error

    refute JSON.encode!(error) =~ "secret"
    refute File.exists?(path)

    assert %{save: :saved, position: 5, command_count: 4, event_count: 6} =
             Tenet.reproduce(@source, fail)

    assert Tenet.load_commands!(path) == @commands
    assert %{save: {:failed, :eexist}, contract: :violation} = Tenet.reproduce(@source, fail)
  end
end
