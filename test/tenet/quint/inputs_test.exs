defmodule Tenet.Quint.InputsTest do
  use ExUnit.Case, async: false

  alias Tenet.Quint.Inputs

  @moduletag :tmp_dir
  @tick %{"choice" => ["tick"]}
  @init %{"mbt::actionTaken" => "init"}

  setup %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    spec = Path.join(dir, "model.qnt")
    File.write!(spec, "module model {}")
    %{spec: spec}
  end

  defp generate(dir, body) do
    path = Path.join(dir, "quint")

    File.write!(path, """
    #!/bin/sh
    set -eu
    for arg; do case "$arg" in --out-itf=*) out=${arg#--out-itf=};; esac; done
    dir=${out%/*}
    echo "$dir" >> "#{dir}/dirs"
    #{body}
    """)

    File.chmod!(path, 0o700)
  end

  defp walk(states, status \\ "ok") do
    JSON.encode!(%{"#meta" => %{"status" => status}, "states" => states})
  end

  defp write(data, i \\ 0), do: ~s|printf '%s' '#{data}' > "$dir/walk_#{i}.itf.json"|

  defp options(samples \\ 1) do
    [seed: 2, samples: samples, steps: 4, command: &Map.fetch!(&1, "choice")]
  end

  defp cleaned(dir) do
    dirs = File.read!(Path.join(dir, "dirs")) |> String.split("\n", trim: true)
    assert dirs != []
    for path <- dirs, do: refute(File.exists?(path))
  end

  test "missing last walk prevents the first run", %{tmp_dir: dir, spec: spec} do
    generate(dir, write(walk([@init, @tick])))

    assert_raise RuntimeError, ~r/generat.*sample 1/i, fn ->
      Inputs.each!(spec, options(2), fn _, _ -> flunk("partial corpus") end)
    end

    cleaned(dir)
  end

  test "one choice one command", %{tmp_dir: dir, spec: spec} do
    generate(
      dir,
      Enum.map_join(10..0//-1, "\n", fn i ->
        write(walk([@init, @tick, @tick, %{"choice" => ["take", i]}]), i)
      end)
    )

    translate = fn state ->
      send(self(), {:translate, state})
      state["choice"]
    end

    assert :ok =
             Inputs.each!(spec, Keyword.put(options(11), :command, translate), fn commands, i ->
               send(self(), {:run, commands, i})
               :ok
             end)

    for i <- 0..10 do
      assert_received {:translate, @tick}
      assert_received {:translate, @tick}
      assert_received {:translate, %{"choice" => ["take", ^i]}}
      assert_received {:run, commands, index}
      assert index == i
      assert commands == [["tick"], ["tick"], ["take", i]]
    end

    refute_received {:translate, _}
    cleaned(dir)
  end

  test "cleanup follows the callback", %{tmp_dir: dir, spec: spec} do
    generate(dir, "exit 5")

    assert_raise RuntimeError, ~r/generat.*exit_status/i, fn ->
      Inputs.each!(spec, options(), fn _, _ -> flunk() end)
    end

    generate(dir, Enum.map_join(0..1, "\n", &write(walk([@init, @tick]), &1)))

    assert_raise ArgumentError, "fixture", fn ->
      Inputs.each!(spec, options(2), fn _, 0 -> raise ArgumentError, "fixture" end)
    end

    cleaned(dir)
  end

  test "a Quint error is the generation failure", %{tmp_dir: dir, spec: spec} do
    generate(dir, "cat <<'EOF'\n Error [QNT404]: Name 'y' not found\nEOF\nexit 1")

    assert_raise RuntimeError,
                 "Quint generation failed:\n Error [QNT404]: Name 'y' not found",
                 fn ->
                   Inputs.each!(spec, options(), fn _, _ -> flunk() end)
                 end

    cleaned(dir)
  end

  test "only valid bounded walks reach a fixture", %{tmp_dir: dir, spec: spec} do
    valid = walk([@init, @tick])

    for body <- [
          write("{"),
          write(walk([@init, @tick], "error")),
          write(walk([%{}, @tick])),
          write(walk([@init])),
          write(walk([@init, false])),
          write(walk([@init | List.duplicate(@tick, 5)])),
          write(valid) <> ~s|; printf '%8388608s' '' >> "$dir/walk_0.itf.json"|
        ] do
      generate(dir, body)

      assert_raise RuntimeError, ~r/ITF.*sample 0/, fn ->
        Inputs.each!(spec, options(), fn _, _ -> flunk() end)
      end
    end

    cleaned(dir)
  end

  test "a named run has no simulator variables", %{tmp_dir: dir, spec: spec} do
    opts = [seed: 2, samples: 1, steps: 4, test: "tickTest", command: &Map.fetch!(&1, "choice")]
    generate(dir, write(walk([%{"x" => 0}, @tick, @tick])))

    assert :ok =
             Inputs.each!(spec, opts, fn commands, 0 ->
               send(self(), {:run, commands})
               :ok
             end)

    assert_received {:run, [["tick"], ["tick"]]}
    generate(dir, write(walk([false, @tick])))

    assert_raise RuntimeError, ~r/ITF.*sample 0/, fn ->
      Inputs.each!(spec, opts, fn _, _ -> flunk() end)
    end

    cleaned(dir)
  end

  test "an anonymous action explains a failed translation", %{tmp_dir: dir, spec: spec} do
    step = fn name -> %{"mbt::actionTaken" => name, "choice" => ["tick"]} end
    opts = Keyword.put(options(), :command, fn %{"mbt::actionTaken" => "tick"} -> ["tick"] end)
    generate(dir, write(walk([@init, step.("tick"), step.("")])))

    assert_raise RuntimeError, ~r/sample 0, step 2: anonymous action/, fn ->
      Inputs.each!(spec, opts, fn _, _ -> flunk() end)
    end

    generate(dir, write(walk([@init, step.("other")])))
    error = assert_raise RuntimeError, fn -> Inputs.each!(spec, opts, fn _, _ -> flunk() end) end
    assert error.message == "translation failed at sample 0, step 1"

    # The model may leave actions unnamed when the translator does not read the name.
    generate(dir, write(walk([@init, step.("")])))
    assert :ok = Inputs.each!(spec, options(), fn [["tick"]], 0 -> :ok end)
  end

  test "translator failures and size errors stop before execution", %{tmp_dir: dir, spec: spec} do
    for state <- [%{"other" => "SECRET"}, %{"choice" => ["SECRET"]}] do
      generate(dir, write(walk([@init, @tick, state])))

      error =
        assert_raise RuntimeError, ~r/translat.*sample 0.*step 2/i, fn ->
          Inputs.each!(spec, options(), fn _, _ -> flunk() end)
        end

      refute error.message =~ "SECRET"
    end

    generate(dir, write(walk([@init, @tick, @tick])))
    opts = Keyword.put(options(), :command, fn _ -> [String.duplicate("a", 33_000)] end)

    assert_raise RuntimeError, ~r/translat.*sample 0/i, fn ->
      Inputs.each!(spec, opts, fn _, _ -> flunk() end)
    end

    cleaned(dir)
  end
end
