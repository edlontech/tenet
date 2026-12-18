defmodule Tenet.ModelChecking.ArtifactTest do
  use ExUnit.Case, async: true
  alias Tenet.ModelChecking.Artifact
  @moduletag :tmp_dir
  @limit 8 * 1024 * 1024

  test "two publishers leave one complete artifact", %{tmp_dir: dir} do
    path = Path.join(dir, "trace")
    tasks = for i <- 1..2, do: Task.async(fn -> Artifact.publish(path, %{"id" => i}) end)
    results = Task.await_many(tasks)
    assert :ok in results and {:error, :eexist} in results
    assert {:ok, %{"id" => id}} = Artifact.read(path)
    assert Enum.at(results, id - 1) == :ok
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    assert {:error, :enoent} = Artifact.publish(Path.join(dir, "missing/path"), %{})
    assert {:error, :too_large} = Artifact.publish(path, %{"x" => String.duplicate("x", @limit)})
    assert File.ls!(dir) == ["trace"]
  end

  test "one bounded JSON object", %{tmp_dir: dir} do
    path = Path.join(dir, "data")
    assert {:error, :enoent} = Artifact.read(path)
    assert {_, 0} = System.cmd("mkfifo", [path])
    assert {:error, :not_regular} = Artifact.read(path)
    File.rm!(path)
    json = ~s({"x":1}) <> String.duplicate(" ", @limit - 7)
    File.write!(path, json)
    assert {:ok, %{"x" => 1}} = Artifact.read(path)
    File.write!(path, " ", [:append])
    assert {:error, :too_large} = Artifact.read(path)

    for bad <- ["[]", "{} {}", ~s({"x":[{"k":1,"k":2}]}), <<123, 34, 255, 34, 58, 49, 125>>] do
      File.write!(path, bad)
      assert {:error, :invalid_json} = Artifact.read(path)
    end
  end
end
