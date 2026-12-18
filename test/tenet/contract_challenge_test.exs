defmodule Tenet.ContractChallengeTest do
  use ExUnit.Case, async: false
  alias Tenet.Challenge
  @bits "test/fixtures/explore.qnt"
  @life "test/fixtures/lifecycle.qnt"

  test "unavailable checker and invalid input are not violations" do
    assert %{status: :error} = Challenge.contract(@bits, [[:one]], only: [])
    assert %{status: :error} = Challenge.contract(@bits, [[self()]], [])
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", "")
    assert %{status: :error, stage: :prepare} = Challenge.contract(@bits, [[:one]], [])
  end

  @tag :quint
  test "checks each actual history, not simulator agreement" do
    r = Challenge.contract(@bits, [[:one, :one], [:zero, :one]], assumptions: [:fresh])
    assert r.status == :violation

    assert [
             %{status: :supported},
             %{status: :violation, witness: %{phase: :event, trace: 2, event: 2}}
           ] = r.findings

    assert r.assumptions == ["fresh"]
    refute JSON.encode!(r) =~ @bits
  end

  @tag :quint
  test "completion requires an explicit ending" do
    prefix = [:attach, :drain]
    assert %{status: :supported} = Challenge.contract(@life, [prefix], [])
    r = Challenge.contract(@life, [prefix, [:attach, :drain_failed, :detach]], complete: true)
    assert [%{status: :violation, witness: w}, %{status: :supported}] = r.findings
    assert w == %{trace: 1, phase: :completion, event_count: 2}
  end

  @tag :quint
  @tag :tmp_dir
  test "init, search and malformed results remain distinct", %{tmp_dir: dir} do
    path = Path.join(dir, "probe.qnt")

    File.write!(path, """
    module probe {
      pure def tenet(es: List[(str,List[int])], c: bool): (int,str) =
        if (es.head()._1 == "bad") (-1,"SECRET")
        else if (es.head()._1 == "unknown") (-3,"tenet:inconclusive")
        else if (es.head()._1 == "invalid") (-2,"tenet:invalid_model")
        else (0,"SECRET")
    }
    """)

    r = Challenge.contract(path, [[:bad], [:unknown], [:invalid], [:malformed]], [])
    assert %{status: :error, incomplete: true} = r

    assert [
             %{status: :violation, witness: %{phase: :initial}},
             %{status: :inconclusive, witness: %{event: 1}},
             %{status: :invalid_model, witness: %{phase: :initial}},
             %{status: :error, stage: :decode}
           ] = r.findings

    refute JSON.encode!(r) =~ "SECRET"
    File.write!(path, "SECRET")
    assert %{status: :error} = Challenge.contract(path, [[:one]], [])
  end
end
