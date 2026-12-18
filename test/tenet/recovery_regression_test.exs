defmodule Tenet.RecoveryRegressionTest do
  use ExUnit.Case, async: false
  alias Tenet.RecoveryFixture, as: Fixture

  @inputs [["submit", 1], ["lose_ack", 1], ["crash"], ["retry", 1]]
  test "same recovery inputs discriminate actual effects" do
    clean = Fixture.run(@inputs, :clean)
    faulty = Fixture.run(@inputs, :faulty)
    assert Fixture.recovered_after_commit?(clean) == true
    assert Fixture.recovered_after_commit?(faulty) == true
    assert Fixture.recovered_after_commit?([{:committed, 1}]) == :inconclusive
    normal = Fixture.run([["submit", 1]], :clean)
    assert Fixture.recovered_after_commit?(normal) == false

    for events <- [normal, clean],
        do: assert(:ok == Tenet.replay!(events, contract: Fixture.Contract, complete: true))

    assert_raise ExUnit.AssertionError, ~r/at most one effect per job/, fn ->
      Tenet.replay!(faulty, contract: Fixture.Contract, complete: true)
    end

    assert_raise ArgumentError, fn -> Fixture.run(@inputs ++ [["retry", 2]], :clean) end
  end

  @tag :tmp_dir
  test "commands survive without Quint", %{tmp_dir: dir} do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    file = Path.join(dir, "inputs.json")

    File.write!(
      file,
      ~s|{"version":1,"commands":[["submit",1],["lose_ack",1],["crash"],["retry",1]]}|
    )

    inputs = Tenet.load_commands!(file)
    assert Enum.count(Fixture.run(inputs, :clean), &(&1 == {:committed, 1})) == 1
    assert Enum.count(Fixture.run(inputs, :faulty), &(&1 == {:committed, 1})) == 2
  end
end
