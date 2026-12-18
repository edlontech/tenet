defmodule Tenet.Quint.VerificationCLITest do
  use ExUnit.Case, async: false
  use AssertEventually, timeout: 3000
  alias Tenet.Quint.CLI
  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    spec = Path.join(dir, "two words.qnt")
    File.write!(spec, "module demo { val tenetResult = 1 }")
    %{spec: spec}
  end

  defp fake(dir, body) do
    path = Path.join(dir, "quint")

    File.write!(path, """
    #!/bin/sh
    set -eu
    if read -r line; then exit 3; fi
    out=${4#--out=}
    itf=${5#--out-itf=}
    printf '%s\\n' "$1" "$2" "$3" "$out" > "#{dir}/args"
    #{body}
    """)

    File.chmod!(path, 0o700)
  end

  test "read both outputs even on exit one", %{tmp_dir: dir, spec: spec} do
    fake(dir, ~S|echo '{"trace":[]}' > "$out"; echo '{"loop":0}' > "$itf"; exit 1|)

    assert {:ok, {1, %{"trace" => []}, {:ok, %{"loop" => 0}}}} =
             CLI.verify(Path.relative_to_cwd(spec), ["--invariant=safe"])

    assert ["verify", ^spec, "--invariant=safe", out] = args(dir)
    refute File.exists?(Path.dirname(out))
    fake(dir, ~S|echo '{}' > "$out"|)
    assert {:ok, {0, _, :missing}} = CLI.verify(spec, ["--temporal=live"])
    fake(dir, ~S|echo '{}' > "$out"; echo '[' > "$itf"|)
    assert {:ok, {0, _, {:error, :invalid_json}}} = CLI.verify(spec, ["--temporal=live"])

    for cmd <- ["exit 1", "kill -TERM $$", "printf '%32768s' a; printf '%32769s' b >&2"] do
      fake(dir, cmd)
      assert {:error, {_, reason}} = CLI.verify(spec, ["--temporal=live"])
      assert is_atom(reason)
      refute File.exists?(Path.dirname(List.last(args(dir))))
    end

    refute_received {:stdout, _, _}
  end

  test "owner cancellation cleans private outputs", %{tmp_dir: dir, spec: spec} do
    fake(dir, ~S|echo '{}' > "$out"; kill -STOP $$|)
    pid = spawn(fn -> CLI.verify(spec, ["--invariant=safe"]) end)
    assert_eventually(File.regular?(Path.join(dir, "args")))
    out = List.last(args(dir))
    assert_eventually(File.regular?(out))
    private = Path.dirname(out)
    assert Bitwise.band(File.stat!(private).mode, 0o777) == 0o700
    Process.exit(pid, :kill)
    assert_eventually(not File.exists?(private))
  end

  defp args(dir), do: dir |> Path.join("args") |> File.read!() |> String.split("\n", trim: true)
end
