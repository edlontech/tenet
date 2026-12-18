defmodule Mix.Tasks.TenetTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Tenet.Discovery.CLI

  test "one safe document on target failure" do
    for {kind, args} <- [
          {:discovery, ["broken"]},
          {:challenge, ["broken"]},
          {:challenge, ["NotAModule"]},
          {:discovery, ["test/fixtures/lifecycle.qnt"]},
          {:discovery, ["lifecycle", "--unknown"]},
          {:challenge, []}
        ] do
      output = capture_io(fn -> assert CLI.execute(kind, args ++ ["--format", "json"]) == 2 end)
      assert [doc, ""] = String.split(output, "\n")
      assert %{"version" => 1, "status" => "error"} = JSON.decode!(doc)
      refute doc =~ "SECRET"
    end

    assert capture_io(fn -> assert CLI.execute(:discovery, ["broken"]) == 2 end) =~
             "discovery: error"
  end

  test "either flag spelling selects JSON, and a bad flag is not blamed on the target" do
    for args <- [["nope", "--format=json"], ["--format", "json", "nope"]] do
      output = capture_io(fn -> assert CLI.execute(:discovery, args) == 2 end)
      assert %{"stage" => "target", "reason" => "unknown_target"} = JSON.decode!(output)
    end

    output = capture_io(fn -> assert CLI.execute(:discovery, ["nope", "--format=xml"]) == 2 end)
    assert output =~ "reason: :invalid_options"
  end

  test "exit decisions do not halt ExUnit" do
    for status <- [:completed, :supported], do: assert(CLI.exit_code(%{status: status}) == 0)
    for status <- [:violation, :contradicted], do: assert(CLI.exit_code(%{status: status}) == 1)

    for status <- [:error, :inconclusive, :invalid_model],
        do: assert(CLI.exit_code(%{status: status}) == 2)
  end

  @tag :quint
  test "compiled targets stand alone and discovery exceptions exit zero" do
    args = ["lifecycle", "--format", "json"]
    one = capture_io(fn -> assert Mix.Tasks.Tenet.Challenge.run(args) == :ok end)
    assert %{"status" => "supported", "version" => 1} = JSON.decode!(one)
    two = capture_io(fn -> assert Mix.Tasks.Tenet.Discover.run(args) == :ok end)
    assert %{"status" => "completed", "contradicted" => [_ | _]} = JSON.decode!(two)
  end
end
