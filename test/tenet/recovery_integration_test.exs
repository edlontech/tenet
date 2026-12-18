defmodule Tenet.RecoveryIntegrationTest do
  use ExUnit.Case, async: false
  alias Tenet.RecoveryFixture, as: Fixture
  @moduletag :quint
  @moduletag timeout: 180_000
  @model "test/fixtures/recovery.qnt"
  @opts [backend: :apalache, max_steps: 4]

  test "a corrected model still supplies a useful witness" do
    assert %{status: :checked, scope: :bounded} =
             Tenet.verify(@model, [invariant: "atMostOneEffect"] ++ @opts)

    assert %{status: :reached, private: %{"states" => [_ | _]}} =
             Tenet.witness(@model, [observation: "recoveryAfterCommit"] ++ @opts)
  end

  defp translate(%{states: [_initial | rest]}) do
    commands =
      Enum.map(rest, fn %{"job" => %{"input" => input}} ->
        case input do
          "crash" -> [input]
          tag when tag in ["submit", "retry", "lose_ack"] -> [tag, 1]
        end
      end)

    send(self(), {:translated, commands})
    {:ok, commands}
  end

  @tag :tmp_dir
  test "one counterexample two implementations", %{tmp_dir: dir} do
    file = Path.join(dir, "counterexample.itf.json")
    regression = Path.join(dir, "regression.json")
    search = [invariant: "atMostOneEffect", step: "faulty", save_to: file] ++ @opts

    assert %{status: :counterexample, save: :saved, trace: %{kind: :finite}} =
             report = Tenet.verify(@model, search)

    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)

    opts = [
      commands: &translate/1,
      contract: Fixture.Contract,
      reached?: &Fixture.recovered_after_commit?/1,
      complete: true
    ]

    assert %{
             scenario: :reached,
             contract: :violation,
             rule: "at most one effect per job",
             save: :saved
           } =
             Tenet.reproduce(
               report,
               [run: &Fixture.run(&1, :faulty), save_to: regression] ++ opts
             )

    assert_received {:translated, commands}

    assert %{source: :itf, scenario: :reached, contract: :satisfied} =
             Tenet.reproduce({:itf, file}, [run: &Fixture.run(&1, :clean)] ++ opts)

    assert_received {:translated, ^commands}
    assert ^commands = Tenet.load_commands!(regression)
    assert Enum.count(Fixture.run(commands, :faulty), &(&1 == {:committed, 1})) == 2
    assert Enum.count(Fixture.run(commands, :clean), &(&1 == {:committed, 1})) == 1
    assert {:suppressed, 1} in Fixture.run(commands, :clean)
  end
end
