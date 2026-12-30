defmodule Mix.Tasks.TenetModelTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  import Tenet.TestVerifier
  alias Tenet.ModelChecking.CLI
  @moduletag :tmp_dir
  setup :install
  @model "test/fixtures/lifecycle.qnt"
  @stage %{stage: "verifying", status: "ok", errors: []}

  test "flags reach the query and the exit code follows the verdict", %{tmp_dir: dir} do
    respond(dir, 0, @stage)
    flags = ["--invariant", "safe", "--backend", "apalache", "--max-steps", "2"]

    output =
      capture_io(fn ->
        assert Mix.Tasks.Tenet.Verify.run([@model, "--format", "json" | flags]) == :ok
      end)

    assert [doc, ""] = String.split(output, "\n")

    assert %{
             "version" => 1,
             "kind" => "verification",
             "status" => "checked",
             "query" => %{"type" => "invariant", "label" => "safe"},
             "scope" => "bounded",
             "max_steps" => 2
           } = JSON.decode!(doc)

    respond(dir, 1, %{@stage | status: "violation"})

    assert capture_io(fn -> assert CLI.execute(:verification, [@model | flags]) == 1 end) =~
             "verification: counterexample"

    respond(dir, 1, %{@stage | status: "not observed"})

    output =
      capture_io(fn ->
        args = [@model, "--observation", "ready", "--format=json"]
        assert catch_exit(Mix.Tasks.Tenet.Witness.run(args)) == {:shutdown, 1}
      end)

    assert %{"kind" => "witness", "status" => "not_reached"} = JSON.decode!(output)
  end

  test "one error document for a missing model, query or flag", %{tmp_dir: dir} do
    respond(dir, 0, @stage)

    for args <- [
          [],
          [@model],
          [@model, "extra.qnt", "--invariant", "safe"],
          [@model, "--observation", "ready"],
          [@model, "--invariant", "safe", "--temporal", "live"],
          [@model, "--invariant", "safe", "--unknown"],
          ["missing.qnt", "--invariant", "safe"]
        ] do
      output =
        capture_io(fn -> assert CLI.execute(:verification, args ++ ["--format", "json"]) == 2 end)

      assert [doc, ""] = String.split(output, "\n")
      assert %{"version" => 1, "kind" => "verification", "status" => "error"} = JSON.decode!(doc)
    end

    refute File.exists?(Path.join(dir, "args"))
  end
end
