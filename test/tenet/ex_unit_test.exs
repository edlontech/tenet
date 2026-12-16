defmodule Tenet.ExUnitTest do
  use ExUnit.Case, async: true

  @fixture "test/fixtures/observation_cases.exs"
  @secret "RAW-OBSERVATION-SENTINEL"
  @rule "precondition at event 3 · remove pending only"

  setup_all do
    args = ["-pa", Application.app_dir(:tenet, "ebin"), @fixture]

    {output, status} =
      System.cmd(System.find_executable("elixir"), args,
        cd: Path.expand("../..", __DIR__),
        env: [{"TENET_FIXTURE_SECRET", @secret}],
        stderr_to_stdout: true
      )

    %{output: output, status: status}
  end

  test "same ids in overlapping cases", %{output: output, status: status} do
    assert status == 2, output
    assert output =~ "overlap confirmed"

    assert output =~
             ~r/test duplicate removal \(FaultySession\)\s+#{Regex.escape(@fixture)}:\d+\s+QueueContract · #{@rule}/

    refute output =~ "(HealthySession)"
    assert output =~ "released healthy: stopped"
    assert output =~ "released faulty: stopped"
  end

  test "source stops before cleanup", %{output: output} do
    assert output =~
             ~r/test unsealed source \(Shutdown\)\s+#{Regex.escape(@fixture)}:\d+\s+\*\* \(RuntimeError\) observation drain failed: :source_lost/

    assert output =~ "released lost: stopped"
    assert output =~ "released manual: alive"
    assert output =~ "released body: stopped"

    assert output =~
             ~r/test body failure \(Shutdown\)\s+#{Regex.escape(@fixture)}:\d+\s+original body failure/

    assert output =~ "Result: 3/6 passed"
    assert output =~ "Failed: 3 tests"
  end

  test "redaction precedes reporting", %{output: output} do
    refute output =~ @secret

    assert output =~
             "Replay: Tenet.replay!([{:queued, 7}, {:removed, 7}, {:removed, 7}], contract: QueueContract"

    assert output =~ "direct: QueueContract · #{@rule}"
  end
end
