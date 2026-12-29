defmodule Tenet.ExplorationTest do
  use ExUnit.Case, async: false

  @moduletag :tmp_dir
  @walk [["submit", 1], ["tick"], ["cancel", 1]]
  @history [{:queued, 1}, {:started, 1}, {:cancelled, 1}]

  setup %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    model = Path.join(dir, "model.qnt")
    File.write!(model, "module model {}")
    target = Path.join(dir, "kept.json")
    owner = self()

    run = fn commands ->
      assert self() == owner
      send(owner, {:ran, commands})
      @history
    end

    options = [
      model: model,
      contract: model,
      seed: 0,
      samples: 2,
      steps: 3,
      command: &Map.fetch!(&1, "choice"),
      run: run,
      save_to: target
    ]

    %{options: options, target: target, log: Path.join(dir, "calls")}
  end

  defp quint(dir, response) do
    executable = Path.join(dir, "quint")
    states = [%{"mbt::actionTaken" => "init"} | Enum.map(@walk, &%{choice: &1})]
    data = JSON.encode!(%{"#meta" => %{status: "ok"}, "states" => states})

    File.write!(executable, """
    #!/bin/sh
    set -eu
    echo "$1" >> "#{dir}/calls"
    if [ "$1" != repl ]; then
      for arg; do case "$arg" in --out-itf=*) out=${arg#--out-itf=};; esac; done
      for n in 0 1; do echo '#{data}' > "${out%/*}/walk_$n.itf.json"; done
    else
      read -r line
      echo "$line" >> "#{dir}/calls"
      #{response}
    fi
    """)

    File.chmod!(executable, 0o700)
  end

  test "invalid options start nothing", %{tmp_dir: dir, options: opts, log: log} do
    quint(dir, "exit 4")

    for key <- [:model, :contract, :command, :run, :seed, :samples, :steps] do
      assert_raise ArgumentError, fn -> Tenet.explore!(Keyword.delete(opts, key)) end
    end

    for {key, value} <- [
          model: :native,
          contract: Tenet,
          contract: "missing.qnt",
          run: fn -> [] end,
          command: 1,
          seed: -1,
          seed: 0.1,
          samples: 0,
          samples: 1001,
          steps: 2.0,
          steps: 1001,
          complete: 1,
          save_to: false,
          save_to: "",
          save_to: Path.join(dir, "missing/out"),
          unknown: 1
        ] do
      assert_raise ArgumentError, fn -> Tenet.explore!(Keyword.put(opts, key, value)) end
    end

    assert_raise ArgumentError, fn -> Tenet.explore!([{:seed, 2} | opts]) end
    assert_raise ArgumentError, fn -> Tenet.explore!(%{}) end
    refute File.exists?(log)
    refute File.exists?(Path.join(dir, "missing"))
  end

  test "a named run replaces the sample budget", %{tmp_dir: dir, options: opts, log: log} do
    quint(dir, ~S|printf '0\n""\n'|)
    named = Keyword.drop(opts, [:samples, :steps])

    for bad <- ["two words", "", 1, false] do
      assert_raise ArgumentError, fn -> Tenet.explore!([{:test, bad} | named]) end
    end

    for key <- [:samples, :steps] do
      assert_raise ArgumentError, fn ->
        Tenet.explore!([{:test, "cancelTest"}, {key, 1} | named])
      end
    end

    refute File.exists?(log)
    assert :ok = Tenet.explore!([{:test, "cancelTest"} | named])
    assert_received {:ran, @walk}
    refute_received {:ran, _}
    assert ["test", "repl", _] = String.split(File.read!(log), "\n", trim: true)
  end

  test "only actual observations go to the checker once per sample", %{
    tmp_dir: dir,
    options: opts,
    target: target,
    log: log
  } do
    quint(dir, ~S|printf '0\n""\n'|)
    assert :ok = Tenet.explore!([{:complete, true} | opts])
    assert_received {:ran, @walk}
    assert_received {:ran, @walk}
    refute_received {:ran, _}

    input =
      ~s|val tenetResult = tenet([("queued", [1]), ("started", [1]), ("cancelled", [1])], true)|

    assert String.split(File.read!(log), "\n", trim: true) == [
             "run",
             "repl",
             input,
             "repl",
             input
           ]

    refute File.exists?(target)
  end

  test "event two still saves the whole walk", %{tmp_dir: dir, options: opts, target: target} do
    quint(dir, ~S|printf '2\n"bad start"\n'|)

    error =
      assert_raise ExUnit.AssertionError, fn -> Tenet.explore!(Keyword.delete(opts, :save_to)) end

    assert error.message =~ "not requested"
    refute File.exists?(target)
    assert_received {:ran, @walk}
    error = assert_raise ExUnit.AssertionError, fn -> Tenet.explore!(opts) end
    assert error.message =~ "event 2 · bad start"
    assert error.message =~ "seed 0 · sample 0 · 3 commands"
    assert error.message =~ target
    assert_received {:ran, @walk}
    refute_received {:ran, _}
    assert Tenet.load_commands!(target) == @walk
  end

  test "save failure preserves the rule", %{tmp_dir: dir, options: opts, target: target} do
    File.write!(target, "original")
    quint(dir, ~S|printf '4\n"drained"\n'|)

    error =
      assert_raise ExUnit.AssertionError, fn -> Tenet.explore!([{:complete, true} | opts]) end

    assert error.message =~ "completion after event 3 · drained"
    assert error.message =~ "not saved: :eexist"
    assert File.read!(target) == "original"
  end

  test "fixture assertion is not a counterexample", %{
    tmp_dir: dir,
    options: opts,
    target: target,
    log: log
  } do
    quint(dir, "exit 9")

    for exception <- [ExUnit.AssertionError, ArgumentError] do
      run = fn _ -> raise exception, message: "my fixture" end
      error = assert_raise exception, fn -> Tenet.explore!(Keyword.put(opts, :run, run)) end
      assert error.message == "my fixture"
    end

    for bad <- [[], [:a | :tail], :error, List.duplicate(:a, 1001)] do
      assert_raise RuntimeError, ~r/capture/, fn ->
        Tenet.explore!(Keyword.put(opts, :run, fn _ -> bad end))
      end
    end

    assert_raise RuntimeError, ~r/translat/, fn ->
      Tenet.explore!(Keyword.put(opts, :command, fn _ -> nil end))
    end

    refute File.read!(log) =~ "repl"
    refute File.exists?(target)
  end

  test "non-verdicts stop at the current sample without a file", %{
    tmp_dir: dir,
    options: opts,
    target: target
  } do
    for {response, reason} <- [
          {~S|printf '%s\n' -2 '"tenet:invalid_model"'|, "invalid_model at initialization"},
          {~S|printf '%s\n' -5 '"tenet:inconclusive"'|, "inconclusive at event 3"},
          {~S|printf '4\n"out of bounds"\n'|, "decode"},
          {"exit 1", "exit_status"}
        ] do
      quint(dir, response)
      error = assert_raise RuntimeError, fn -> Tenet.explore!(opts) end
      assert error.message =~ reason
      assert_received {:ran, @walk}
      refute_received {:ran, _}
      refute File.exists?(target)
    end
  end
end
