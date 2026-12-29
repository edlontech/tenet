defmodule Tenet.Quint.CLITest do
  use ExUnit.Case, async: false

  alias Tenet.Quint.CLI

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    spec = Path.join([dir, "specs with spaces", "queue_1.qnt"])
    File.mkdir_p!(Path.dirname(spec))
    File.write!(spec, "module queue_1 {}")
    %{spec: spec}
  end

  defp executable(dir, body) do
    path = Path.join(dir, "quint")
    File.write!(path, "#!/bin/sh\nset -eu\n" <> body)
    File.chmod!(path, 0o700)
  end

  @expression ~s|tenet([("queued", [7])], true)|

  @simulation [seed: 12, samples: 3, steps: 4]

  test "one simulation writes the requested corpus", %{tmp_dir: dir, spec: spec} do
    out = Path.dirname(spec)
    log = Path.join(dir, "request")
    executable(dir, ~s|printf '%s\\n' "$@" >> "#{log}"|)
    assert :ok = CLI.generate(Path.relative_to_cwd(spec), out, @simulation)

    assert File.read!(log) == """
           run
           #{spec}
           --backend=rust
           --n-threads=1
           --mbt
           --seed=12
           --max-samples=3
           --n-traces=3
           --max-steps=4
           --out-itf=#{out}/walk_{seq}.itf.json
           """
  end

  test "a named run is one seeded trace", %{tmp_dir: dir, spec: spec} do
    log = Path.join(dir, "request")
    executable(dir, ~s|printf '%s\\n' "$@" >> "#{log}"|)
    assert :ok = CLI.generate(spec, dir, seed: 12, test: "commitTest")

    assert File.read!(log) == """
           test
           #{spec}
           --backend=rust
           --seed=12
           --max-samples=1
           --match=^commitTest$
           --out-itf=#{dir}/walk_{seq}.itf.json
           """
  end

  test "simulation output is not a verdict", %{tmp_dir: dir, spec: spec} do
    generate = fn -> CLI.generate(spec, dir, @simulation) end
    assert {:error, :quint_not_found} = generate.()
    executable(dir, "echo progress")
    assert :ok = generate.()
    executable(dir, ~S|printf '0\n""\nSECRET'; exit 2|)
    assert {:error, {:exit_status, 2}} = generate.()
    executable(dir, "kill -TERM $$")
    assert {:error, {:signal, _}} = generate.()
    executable(dir, ~S|printf '0\n""'; printf '%65533s' x >&2|)
    assert {:error, :output_too_large} = generate.()
  end

  test "Quint's first error arrives without model state or events", %{tmp_dir: dir, spec: spec} do
    block =
      " Error [QNT510]: Out of bounds, nth(5)\n\n  at /m.qnt:5:28\n  5:   x' = [1].nth(5)\n       ^^^^^^^^^^"

    dump = "An example execution:\n{ secret: \"SECRET\" }\n\n"
    executable(dir, "cat <<'EOF'\n#{dump}#{block}\n\nerror: Runtime error\nEOF\nexit 1\n")
    assert CLI.generate(spec, dir, @simulation) == {:error, {:quint, block}}

    block =
      " Error [QNT510]: Out of bounds, nth(9)\n\n  at <modules>:1:30\n    e.nth(9)\n    ^^^^^^^^"

    call = "    at tenet([(\"queued\", [4242])], true) (<input-0>:0:19)"
    executable(dir, "cat <<'EOF'\nruntime error:\n#{block}\n#{call}\nEOF\n")
    assert CLI.run(spec, @expression) == {:error, {:quint, block}}

    message = " Error [QNT404]: Name 'tenet' not found"

    for context <- [
          "\n  at <input-0>:0:19\n  val tenetResult = tenet([(\"queued\", [4242])], true)\n  ^^^^^",
          "\n  at tenet(4242)"
        ] do
      executable(dir, "cat <<'EOF'\n#{message}#{context}\nEOF\n")
      assert CLI.run(spec, @expression) == {:error, {:quint, message}}
    end
  end

  test "one invocation per trace", %{tmp_dir: dir, spec: spec} do
    log = Path.join(dir, "request")

    executable(dir, """
    printf '%s\\n' "$@" >> "#{log}"
    while IFS= read -r line; do
      printf '%s\\n' "$line" >> "#{log}"
      if [ "$line" = .exit ]; then break; fi
    done
    printf '\\n2\\n"queue drained"\\n'
    """)

    assert {:ok, "\n2\n\"queue drained\"\n"} = CLI.run(spec, @expression)

    assert File.read!(log) == """
           repl
           -q
           --backend=rust
           -r
           #{spec}::queue_1
           val tenetResult = #{@expression}
           tenetResult._1
           tenetResult._2
           .exit
           """
  end

  test "load errors, collisions and nonzero exits never yield a verdict", %{
    tmp_dir: dir,
    spec: spec
  } do
    executable(dir, ~S|printf 'Error: load failed SECRET\n0\n""\n'|)
    assert {:error, :invalid_output} = CLI.run(spec, @expression)

    executable(dir, ~S|printf '0\n""\n'; echo 'SECRET' >&2; exit 17|)
    assert {:error, {:exit_status, 17}} = CLI.run(spec, @expression)

    File.write!(spec, ~s|module queue_1 { pure val tenetResult = (0, "") }|)
    assert {:error, :reserved_name} = CLI.prepare(spec)
    assert {:error, :reserved_name} = CLI.run(spec, @expression)
  end

  test "oversized output and abrupt exits reap the child", %{tmp_dir: dir, spec: spec} do
    for {mode, action, reason} <- [
          {:flood, "printf '%65537s' x >&2; wait", :output_too_large},
          {:abrupt, "exit 19", {:exit_status, 19}}
        ] do
      ready = Path.join(dir, "#{mode}.pids")

      executable(dir, """
      /bin/sleep 4 >/dev/null 2>&1 &
      echo "$$ $!" > "#{ready}"
      #{action}
      """)

      assert {:error, ^reason} = CLI.run(spec, @expression)
      [cli, evaluator] = String.split(File.read!(ready))
      assert_stopped(cli)
      assert_stopped(evaluator)
    end
  end

  test "a stalled checker is reaped when its caller is killed", %{tmp_dir: dir, spec: spec} do
    ready = Path.join(dir, "stall.pids")

    executable(dir, """
    /bin/sleep 4 >/dev/null 2>&1 &
    echo "$$ $!" > "#{ready}"
    wait
    """)

    {caller, ref} = spawn_monitor(fn -> CLI.run(spec, @expression) end)
    refute_receive {:DOWN, ^ref, :process, ^caller, _}, 400
    Process.exit(caller, :kill)
    [cli, evaluator] = String.split(File.read!(ready))
    assert_stopped(cli)
    assert_stopped(evaluator)
  end

  defp assert_stopped(pid) do
    assert Enum.any?(1..30, fn _ ->
             case System.cmd("/bin/ps", ["-o", "stat=", "-p", pid], stderr_to_stdout: true) do
               {"", 1} -> true
               {state, 0} -> String.starts_with?(String.trim(state), "Z")
             end
           end),
           "process #{pid} survived checker cleanup"
  end

  test "exactly 64 KiB is accepted; leading diagnostics and excess bytes are not", %{
    tmp_dir: dir,
    spec: spec
  } do
    executable(dir, ~S|printf '%65532s0\n""' ''|)
    assert {:ok, response} = CLI.run(spec, @expression)
    assert byte_size(response) == 65_536
    executable(dir, ~S|printf '%65533s0\n""' ''|)
    assert {:error, :output_too_large} = CLI.run(spec, @expression)
  end

  test "comments and strings don't shadow bindings", %{tmp_dir: dir, spec: spec} do
    executable(dir, "exit 1")
    File.write!(spec, ~s|// tenetResult\nmodule queue_1 { pure val msg = "tenetResult" }|)
    assert {:ok, ^spec} = CLI.prepare(spec)
  end

  test "the transport accepts projection whitespace but not appended diagnostics", %{
    tmp_dir: dir,
    spec: spec
  } do
    executable(dir, ~S|printf '\r\n0 \r\n  ""\r\n'|)
    assert {:ok, "\r\n0 \r\n  \"\"\r\n"} = CLI.run(spec, @expression)
    executable(dir, ~S|printf '0\n"" error'|)
    assert {:error, :invalid_output} = CLI.run(spec, @expression)
  end

  test "preflight does not start a checker", %{tmp_dir: dir, spec: spec} do
    assert {:error, :quint_not_found} = CLI.prepare(spec)
    marker = Path.join(dir, "called")
    executable(dir, ~s|echo called > "#{marker}"|)
    assert {:ok, ^spec} = CLI.prepare(Path.relative_to_cwd(spec))
    refute File.exists?(marker)

    for name <- ["bad.qnt.txt", "bad-name.qnt", "2queue.qnt", "x::q.qnt", "bad\n.qnt"] do
      path = Path.join(dir, name)
      File.write!(path, "module queue_1 {}")
      assert {:error, _} = CLI.prepare(path)
    end

    assert {:error, _} = CLI.prepare(Path.join(dir, "missing.qnt"))
    directory = Path.join(dir, "directory.qnt")
    File.mkdir!(directory)
    assert {:error, _} = CLI.prepare(directory)
    File.chmod!(spec, 0o000)
    assert {:error, _} = CLI.prepare(spec)
    refute File.exists?(marker)
  end
end
