defmodule Tenet.ScenarioTest do
  use ExUnit.Case, async: false

  alias Tenet.Scenario

  @moduletag :tmp_dir

  test "native walk survives a round trip", %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)

    walk = [
      ["acquire", 2],
      ["acquire", 2],
      ["write", 2, 1],
      ["acquire", 2],
      ["release", 2, 1],
      ["renew", 2, 1],
      ["write", 2, 1],
      ["acquire", 2],
      ["release", 2, 1],
      ["release", 1, 1],
      ["renew", 1, 1],
      ["release", 2, 1],
      ["write", 2, 2],
      ["release", 1, 2],
      ["acquire", 2],
      ["release", 1, 2]
    ]

    for {name, commands} <- [{"walk", walk}, {"clock", [["tick"], ["tick"]]}] do
      file = Path.join(dir, name)
      assert :ok = Scenario.save(file, commands)
      assert JSON.decode!(File.read!(file)) == %{"version" => 1, "commands" => commands}
      assert Tenet.load_commands!(file) == commands
    end
  end

  test "two writers never replace a scenario", %{tmp_dir: dir} do
    file = Path.join(dir, "walk.json")
    writes = for id <- [1, 2], do: Task.async(fn -> Scenario.save(file, [["grant", id]]) end)
    results = Task.await_many(writes)
    assert Enum.sort(results) == [:ok, {:error, :eexist}]
    winner = Enum.find_index(results, &(&1 == :ok)) + 1
    assert Tenet.load_commands!(file) == [["grant", winner]]
    assert {:error, :enoent} = Scenario.save(Path.join(dir, "missing/path"), [["tick"]])
    assert File.ls!(dir) == ["walk.json"]
  end

  test "only bounded v1 command data is loaded", %{tmp_dir: dir} do
    file = Path.join(dir, "data")
    assert_raise File.Error, fn -> Tenet.load_commands!(file) end
    max = 9_007_199_254_740_991

    for commands <- [
          [],
          [[]],
          [["BAD"]],
          [["a\n"]],
          [["a", "SECRET"]],
          [["x", 1.0]],
          [["x", max + 1]],
          [["x", -max - 1]],
          List.duplicate(["a"], 1001)
        ] do
      File.write!(file, JSON.encode!(%{version: 1, commands: commands}))
      assert_raise ArgumentError, fn -> Tenet.load_commands!(file) end
    end

    for data <- [
          "",
          "{",
          ~s({"version":2,"commands":[["x"]]}),
          ~s({"version":1,"commands":[["x"]],"fault":true})
        ] do
      File.write!(file, data)
      assert_raise ArgumentError, fn -> Tenet.load_commands!(file) end
    end

    assert {:ok, _} = Scenario.encode(List.duplicate(["ok_2", -max, max], 1000))
    assert {:error, _} = Scenario.encode([["a"] | :bad])
    tag = String.duplicate("a", 65_536 - 31)
    assert {:ok, full} = Scenario.encode([[tag]])
    assert byte_size(full) == 65_536
    assert {:error, _} = Scenario.encode([[tag <> "a"]])
    File.write!(file, full)
    assert [[^tag]] = Tenet.load_commands!(file)
    File.write!(file, full <> " ")
    assert_raise ArgumentError, fn -> Tenet.load_commands!(file) end
  end
end
