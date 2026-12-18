defmodule Tenet.Quint.VerificationTest do
  use ExUnit.Case, async: false
  import Tenet.TestVerifier
  alias Tenet.Quint.Verification
  @moduletag :tmp_dir
  setup :install
  @path "test/fixtures/lifecycle.qnt"
  @query {:invariant, "safe"}
  @goal {:observation, "ready"}
  @ok %{stage: "verifying", status: "ok", errors: []}

  test "extra flags cannot replace the query or destinations", %{tmp_dir: dir} do
    respond(dir, 0, @ok)

    for key <-
          ~w(no-invariant no-no-invariant invariants temporal observation search-observations inductive-invariant out out-itf outItf no-out input backend max-steps no-step --a a=b o) do
      assert {:error, _} = Verification.run(@path, @query, quint: [{key, true}])
    end

    for opts <- [
          [quint: ["p"]],
          [quint: [{"choices", ["foo", "--out=x"]}]],
          [backend: :a, backend: :b],
          [temporal: "other"]
        ] do
      assert {:error, _} = Verification.run(@path, @query, opts)
    end

    for name <- ["true", "a,b", "", "--version"] do
      assert {:error, _} = Verification.run(@path, {:invariant, name}, [])
    end

    assert {:ok, {%{backend: "future", scope: :unknown}, :missing}} =
             Verification.run(@path, {:temporal, "live"},
               backend: :future,
               quint: [{"feature", true}, {"limit", 2}, {"choices", ["b", "b", "a"]}]
             )

    assert File.read!(Path.join(dir, "args")) ==
             "verify\n#{Path.expand(@path)}\n--no-invariant\n--temporal=live\n--backend=future\n--feature\n--limit=2\n--choices\nb\nb\na\n"
  end

  test "exit one has two meanings", %{tmp_dir: dir} do
    for {q, code, fields, expected} <- [
          {@query, 1, %{status: "violation"}, :counterexample},
          {@goal, 1, %{status: "not observed"}, :not_reached},
          {@query, 0, %{}, :checked},
          {@goal, 0, %{status: "observed", reached: ["ready"]}, :reached},
          {@query, 1, %{status: "violation", violated: ["wrong"]}, :error},
          {@query, 1, %{status: "interrupted"}, :inconclusive},
          {@query, 1, %{stage: "typechecking", status: nil, errors: [%{}]}, :invalid_model},
          {@query, 0, %{errors: [%{}]}, :error},
          {@query, 1, %{}, :error},
          {@query, 0, %{stage: ""}, :error},
          {@goal, 0, %{status: "observed", reached: ["wrong"]}, :error},
          {@goal, 1, %{status: "violation"}, :error},
          {@goal, 0, %{}, :error}
        ] do
      respond(dir, code, Map.merge(@ok, fields))
      assert {:ok, {%{status: ^expected}, :missing}} = Verification.run(@path, q, [])
    end
  end

  test "contradictory structured findings never authorize a verdict", %{tmp_dir: dir} do
    for {query, code, fields} <- [
          {@query, 0, %{reached: ["other"]}},
          {@query, 0, %{message: "failed"}},
          {@query, 1, %{status: "violation", reached: ["other"]}},
          {@goal, 0, %{status: "observed", reached: ["ready"], violated: ["other"]}},
          {@goal, 1, %{status: "not observed", violated: ["other"]}}
        ] do
      respond(dir, code, Map.merge(@ok, fields))
      assert {:ok, {%{status: :error}, :missing}} = Verification.run(@path, query, [])
    end
  end

  test "requested depth is not demonstrated coverage", %{tmp_dir: dir} do
    respond(dir, 0, @ok)

    assert {:ok, {%{scope: :unknown, backend: :unknown, requested_backend: :quint_default}, _}} =
             Verification.run(@path, @query, [])

    refute File.read!(Path.join(dir, "args")) =~ ~r/backend|max-steps/

    for {b, scope, max} <- [{:apalache, :bounded, 4}, {"veil", :finite_instance, :unknown}] do
      assert {:ok, {%{scope: ^scope, max_steps: ^max, requested_max_steps: 4}, _}} =
               Verification.run(@path, @query, backend: b, max_steps: 4)
    end
  end
end
