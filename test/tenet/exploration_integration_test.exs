defmodule Tenet.ExplorationIntegrationTest do
  use ExUnit.Case, async: false

  @moduletag :tmp_dir
  @model "test/fixtures/explore.qnt"

  defp command(%{
         "mbt::nondetPicks" => %{"client" => %{"tag" => "Some", "value" => %{"#bigint" => id}}}
       }),
       do: ["read", String.to_integer(id)]

  defp discover(mode, path) do
    Tenet.explore!(
      model: @model,
      contract: @model,
      seed: 7,
      samples: 1,
      steps: 3,
      command: &command/1,
      run: &run(&1, mode),
      save_to: path
    )
  end

  defp stable!(events) do
    assert Enum.uniq(events) in [[:zero], [:one]]
  end

  @tag :quint
  test "the model judges the history not its prediction" do
    assert :ok = discover(:clean, nil)
    assert_received {:finished, _, [:one, :one, :one]}
    assert_raise FunctionClauseError, fn -> command(%{}) end

    assert_raise ExUnit.AssertionError, ~r/event 2 · stable reads/, fn ->
      discover(:faulty, nil)
    end
  end

  @tag :quint
  test "discovery saves inputs for a different implementation", %{tmp_dir: dir} do
    file = Path.join(dir, "read.json")

    assert_raise ExUnit.AssertionError, ~r/event 2 · stable reads/, fn ->
      discover(:faulty, file)
    end

    assert_received {:finished, commands, [:one, :zero, :one]}
    assert length(commands) == 3
    assert JSON.decode!(File.read!(file)) == %{"version" => 1, "commands" => commands}
    inputs = Tenet.load_commands!(file)
    assert_raise ExUnit.AssertionError, fn -> stable!(run(inputs, :faulty)) end
    stable!(run(inputs, :clean))
    assert_received {:finished, ^inputs, [:one, :zero, :one]}
    assert_received {:finished, ^inputs, [:one, :one, :one]}
    assert_raise RuntimeError, "fixture", fn -> run(inputs, :crash) end

    for _ <- 1..4 do
      assert_received {:stopped, pid}
      refute Process.alive?(pid)
    end
  end

  @tag :quint
  test "a named run directs the same fixture" do
    explore = fn mode, name ->
      Tenet.explore!(
        model: @model,
        contract: @model,
        seed: 7,
        test: name,
        command: fn %{"lastClient" => %{"#bigint" => id}} -> ["read", String.to_integer(id)] end,
        run: &run(&1, mode)
      )
    end

    assert :ok = explore.(:clean, "rereadTest")
    assert_received {:finished, [["read", 2], ["read", 1], ["read", 1]], [:one, :one, :one]}

    assert_raise ExUnit.AssertionError, ~r/event 2 · stable reads/, fn ->
      explore.(:faulty, "rereadTest")
    end

    assert_raise RuntimeError, ~r/Quint generation failed/, fn ->
      explore.(:clean, "missingTest")
    end
  end

  @tag :quint
  test "Quint errors show the model line but no events", %{tmp_dir: dir} do
    model = Path.join(dir, "typo.qnt")

    File.write!(
      model,
      "module typo {\n  var x: int\n  action init = x' = 0\n  action step = x' = x + y\n}\n"
    )

    error =
      assert_raise RuntimeError, fn ->
        Tenet.explore!(
          model: model,
          contract: @model,
          seed: 7,
          samples: 1,
          steps: 3,
          command: &command/1,
          run: &run(&1, :clean)
        )
      end

    assert error.message =~ "Quint generation failed:\n Error [QNT404]: Name 'y' not found"
    assert error.message =~ "action step = x' = x + y"

    contract = Path.join(dir, "deep.qnt")
    signature = "(e: List[(str, List[int])], c: bool): (int, str)"
    tenet = ~s|pure def tenet#{signature} = (e.nth(9)._2.nth(0), "")|

    # The REPL appends Tenet's input, and its events, to the module's last line.
    for {source, model_line?} <- [
          {"module deep {\n  #{tenet}\n}\n", true},
          {"module deep { #{tenet} }\n", false}
        ] do
      File.write!(contract, source)

      error =
        assert_raise RuntimeError, fn -> Tenet.replay!([{:queued, 4242}], contract: contract) end

      assert error.message =~ "Quint run failed:\n Error [QNT510]: Out of bounds, nth(9)"
      assert error.message =~ "e.nth(9)" == model_line?
      refute error.message =~ "4242"
    end
  end

  test "native stability regression needs only a v1 file", %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    file = Path.join(dir, "read.json")
    File.write!(file, ~s|{"version":1,"commands":[["read",2],["read",1],["read",1]]}|)
    commands = Tenet.load_commands!(file)

    for bad <- [["other", 1], ["read"], ["read", 3]] do
      assert_raise ArgumentError, fn -> run(commands ++ [bad], :clean) end
    end

    refute_received {:stopped, _}
    assert_raise ExUnit.AssertionError, fn -> stable!(run(commands, :faulty)) end
    stable!(run(commands, :clean))
  end

  defp run(commands, mode) do
    for command <- commands, command not in [["read", 1], ["read", 2]] do
      raise ArgumentError, "unknown command"
    end

    {:ok, bit} = Agent.start_link(fn -> :one end)

    try do
      events =
        Enum.map(commands, fn ["read", _client] ->
          if mode == :crash, do: raise("fixture")

          Agent.get_and_update(bit, fn value ->
            next = if mode == :faulty and value == :one, do: :zero, else: :one
            {value, next}
          end)
        end)

      send(self(), {:finished, commands, events})
      events
    after
      Agent.stop(bit)
      send(self(), {:stopped, bit})
    end
  end
end
