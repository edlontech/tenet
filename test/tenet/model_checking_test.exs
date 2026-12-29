defmodule Tenet.ModelCheckingTest do
  use ExUnit.Case, async: false
  import Tenet.TestVerifier
  alias Tenet.ModelChecking.Report
  @moduletag :tmp_dir
  setup :install
  @model "test/fixtures/lifecycle.qnt"
  @violation %{stage: "verifying", status: "violation", errors: [], table: "private compiler"}
  @itf %{
    "#meta" => %{"producer" => "other"},
    "loop" => 0,
    "vars" => ["x"],
    "states" => [%{"x" => "private state"}]
  }

  test "simulation cannot stand in for verification or witness search", %{tmp_dir: dir} do
    respond(dir, 0, %{@violation | status: "ok"})
    opts = [quint: [{"random-transitions", true}]]

    assert %{status: :error, stage: :options} = Tenet.verify(@model, [invariant: "safe"] ++ opts)

    assert %{status: :error, stage: :options} =
             Tenet.witness(@model, [observation: "ready"] ++ opts)

    refute File.exists?(Path.join(dir, "args"))
  end

  test "improper lists fail before invoking Quint", %{tmp_dir: dir} do
    for opts <- [
          [assumptions: [:fair | :bad]],
          [quint: [{"verbosity", 1} | :bad]],
          [quint: [{"state-constraints", ["smallQueue" | :bad]}]]
        ] do
      assert %{status: :error, stage: :options} =
               Tenet.verify(@model, [invariant: "safe"] ++ opts)
    end

    refute File.exists?(Path.join(dir, "args"))
  end

  test "one selector one search", %{tmp_dir: dir} do
    respond(dir, 0, %{@violation | status: "ok"}, @itf)

    for options <- [
          nil,
          [],
          [invariant: "a", temporal: "b"],
          [temporal: "b", temporal: "b"],
          [invariant: "a", assumptions: [""]],
          [observation: "a"],
          [invariant: "a", other: true]
        ] do
      assert Tenet.verify(@model, options).status == :error
    end

    assert Tenet.witness(@model, invariant: "a").status == :error

    assert %{status: :checked, trace: :none, assumptions: []} =
             Tenet.verify(@model, invariant: "safe")

    report = Tenet.verify(@model, invariant: "safe", assumptions: [:foo, "b"])
    assert report.assumptions == ["foo", "b"]
    refute Map.has_key?(report, :private)

    assert File.read!(Path.join(dir, "args")) ==
             String.duplicate("verify\n#{Path.expand(@model)}\n--invariant=safe\n", 2)
  end

  test "a different main cannot replace the requested module", %{tmp_dir: dir} do
    respond(dir, 0, Map.merge(@violation, %{status: "ok", main: "other"}))

    assert %{status: :error, main: "lifecycle", stage: :verification} =
             Tenet.verify(@model, invariant: "safe", main: "lifecycle")
  end

  test "verifier failure keeps a bounded local diagnostic but no evidence", %{tmp_dir: dir} do
    message = "type error in /private/model.qnt\n" <> String.duplicate("é", 2000)
    respond(dir, 1, Map.merge(@violation, %{status: "failure", message: message}), @itf)

    report = Tenet.verify(@model, invariant: "safe", save_to: Path.join(dir, "bad.itf.json"))

    assert %{
             status: :error,
             stage: :verification,
             reason: :verifier_failure,
             trace: :none,
             save: :no_artifact,
             diagnostic: diagnostic
           } = report

    assert String.starts_with?(diagnostic, "type error in /private/model.qnt\n")
    assert String.valid?(diagnostic) and byte_size(diagnostic) <= 2048
    refute Map.has_key?(report, :private)
    refute JSON.encode!(Report.public(report)) =~ "private"
  end

  test "a timeout cannot authorize a counterexample", %{tmp_dir: dir} do
    respond(dir, 1, Map.put(@violation, :message, "timeout"), @itf)
    assert %{status: :error, trace: :none} = Tenet.verify(@model, invariant: "safe")
  end

  test "an interrupted diagnostic cannot authorize a completed miss", %{tmp_dir: dir} do
    respond(dir, 1, Map.merge(@violation, %{status: "not observed", message: "interrupted"}))
    assert %{status: :error} = Tenet.witness(@model, observation: "ready")
  end

  test "a missing trace cannot erase a finding", %{tmp_dir: dir} do
    for {itf, trace} <- [
          {nil, :unavailable},
          {"[", :invalid},
          {%{}, :invalid},
          {String.duplicate("a", 8_388_609), :invalid}
        ] do
      respond(dir, 1, @violation, itf)

      assert %{status: :counterexample, trace: ^trace, save: :no_artifact} =
               Tenet.verify(@model, invariant: "safe", save_to: Path.join(dir, "bad.itf.json"))
    end
  end

  test "public summaries are not trace stores", %{tmp_dir: dir} do
    file = Path.join(dir, "data.itf.json")
    respond(dir, 0, Map.merge(@violation, %{status: "observed", reached: ["ready"]}), @itf)

    opts = [
      observation: "ready",
      backend: :veil,
      assumptions: [:fair],
      main: "demo",
      save_to: file
    ]

    assert %{status: :reached, save: :saved} = Tenet.witness(@model, opts)

    %{"#meta" => %{"producer" => "other", "tenet" => info}} =
      saved = JSON.decode!(File.read!(file))

    assert info["query"]["label"] == "ready"

    assert info["sha256"] ==
             Base.encode16(:crypto.hash(:sha256, File.read!(@model)), case: :lower)

    assert put_in(saved, ["#meta"], @itf["#meta"]) == @itf

    assert %{save: {:failed, :eexist}, private: @itf, status: :reached} =
             report = Tenet.witness(@model, opts)

    public = JSON.encode!(Report.public(report))
    refute public =~ "private"
    refute public =~ dir
  end
end
