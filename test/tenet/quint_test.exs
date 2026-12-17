defmodule Tenet.QuintTest do
  use ExUnit.Case, async: false
  use Tenet

  @moduletag :tmp_dir

  defmodule Queue do
    use Tenet.Contract

    def initial_state, do: []
    def transition({:queued, id}, pending), do: pending ++ [id]
    def transition({:removed, id}, pending), do: List.delete(pending, id)
    def transition({:started, _}, [_ | rest]), do: rest

    precondition "only pending prompts can be removed", {:removed, id}, pending do
      assert id in pending
    end

    precondition "start the oldest pending prompt", {:started, id}, pending do
      assert [^id | _] = pending
    end

    completion "queue drained", pending do
      assert pending == []
    end
  end

  defmodule Recorded do
    @behaviour Tenet.Adapter

    def attach(token), do: record(token, :attached, {:ok, token})
    def drain({_, events} = token), do: record(token, :drained, {:ok, events})
    def detach(token), do: record(token, :detached, :ok)

    defp record({log, _}, step, result) do
      Agent.update(log, &(&1 ++ [step]))
      result
    end
  end

  setup do
    %{log: start_supervised!({Agent, fn -> [] end})}
  end

  describe "without the Quint CLI" do
    setup %{tmp_dir: dir} do
      path = System.fetch_env!("PATH")
      on_exit(fn -> System.put_env("PATH", path) end)
      System.put_env("PATH", dir)
      spec = Path.join(dir, "model.qnt")
      File.write!(spec, "module model {}")
      %{spec: spec}
    end

    test "one contract selected before attachment", %{tmp_dir: dir, log: log} do
      File.write!(Path.join(dir, "bad-name.qnt"), "module model {}")
      File.write!(Path.join(dir, "reserved.qnt"), "module reserved { pure val tenetResult = 1 }")

      for {name, reason} <- [
            {"model.qnt", ":quint_not_found"},
            {"missing.qnt", ":not_a_file"},
            {"bad-name.qnt", ":invalid_module"},
            {"reserved.qnt", ":reserved_name"}
          ] do
        contract = Path.join(dir, name)

        for check <- [
              fn -> Tenet.replay!([:delta], contract: contract) end,
              fn -> observe({log, [:delta]}, using: Recorded, contract: contract) end
            ] do
          error = assert_raise ArgumentError, check
          assert error.message =~ reason
        end
      end

      assert Agent.get(log, & &1) == []

      # Native checks never look for the executable.
      events = [{:queued, 7}]
      assert :ok = Tenet.replay!(events, contract: Queue)
      assert Tenet.finish!(observe({log, events}, using: Recorded, contract: Queue)) == events
    end

    test "verdict positions become initial, event and completion diagnostics", %{
      tmp_dir: dir,
      spec: spec
    } do
      events = [:delta, :delta]
      executable(dir, ~S|printf '0\n""\n'|)
      assert :ok = Tenet.replay!(events, contract: spec, complete: true)

      for {index, rule, expected} <- [
            {-1, "bad start", "initial state · bad start"},
            {2, "second", "event 2 · second"},
            {3, "unfinished", "completion after event 2 · unfinished"}
          ] do
        executable(dir, ~s|printf '%s\\n' '#{index}' '"#{rule}"'|)

        assert violation(events, contract: spec, complete: true) ==
                 inspect(spec) <> " · " <> expected
      end
    end

    test "replay has no scenario footer", %{tmp_dir: dir, spec: spec} do
      assert :ok = Tenet.Replay.finish_quint!(spec, [], false, :ok, nil)
      executable(dir, ~S|printf '1\n"stop"\n'|)
      error = assert_raise ExUnit.AssertionError, fn -> Tenet.replay!([:a], contract: spec) end

      assert error.message == """
             #{inspect(spec)} · event 1 · stop
             History: :a
             Replay: Tenet.replay!([:a], contract: #{inspect(spec)}, complete: false)\
             """
    end

    test "search stops without a verdict", %{spec: spec} do
      context = %{seed: 7, sample: 1, command_count: 2, save: :disabled}

      for {reason, i, position} <- [
            {:invalid_model, 0, "initialization"},
            {:inconclusive, 2, "event 2"}
          ] do
        error =
          assert_raise RuntimeError, fn ->
            result = {:error, {:search, {reason, i}}}
            Tenet.Replay.finish_quint!(spec, [:a, :b], false, result, context)
          end

        assert error.message =~ "search #{reason} at #{position}"
        assert error.message =~ "seed 7 · sample 1"
        refute error.message =~ "violation"
      end
    end

    test "search position crosses a digit boundary", %{tmp_dir: dir, spec: spec} do
      executable(dir, ~S|printf '%s\n' '-10' '"tenet:inconclusive"'|)

      assert Tenet.Quint.check(spec, List.duplicate(:delta, 8), false) ==
               {:error, {:search, {:inconclusive, 8}}}
    end

    test "search is not decode", %{tmp_dir: dir, spec: spec, log: log} do
      events = [:a, :b, :c]
      executable(dir, ~S|printf '%s\n' '-5' '"tenet:invalid_model"'|)
      assert Tenet.Quint.check(spec, events, true) == {:error, {:search, {:invalid_model, 3}}}
      handle = observe({log, events}, using: Recorded, contract: spec)

      for check <- [
            fn -> Tenet.replay!(events, contract: spec) end,
            fn -> Tenet.finish!(handle) end
          ] do
        assert_raise RuntimeError, ~r/search.*invalid_model.*3/, check
      end

      assert Agent.get(log, & &1) == [:attached, :drained, :detached]
    end

    test "a Quint error is shown as Quint printed it", %{tmp_dir: dir, spec: spec} do
      block = " Error [QNT404]: Name 'nope' not found\n\n  at <modules>:1:5\n  nope\n  ^^^^"
      executable(dir, "cat <<'EOF'\nsyntax error:\n#{block}\nEOF\n")
      error = assert_raise RuntimeError, fn -> Tenet.replay!([:a], contract: spec) end
      assert error.message == "#{spec}: Quint run failed:\n#{block}"
    end

    test "CLI failures and malformed results stay backend errors", %{
      tmp_dir: dir,
      spec: spec,
      log: log
    } do
      for {body, reason} <- [
            {~S|printf 'error: no tenet\n0\n""\n'|, "Quint run failed: :invalid_output"},
            {~S|printf '0\n""\n'; exit 3|, "Quint run failed: {:exit_status, 3}"},
            {~S|printf '2\n"late"\n'|, "Quint decode failed: :invalid_verdict"}
          ] do
        executable(dir, body)
        handle = observe({log, [:delta]}, using: Recorded, contract: spec)
        error = assert_raise RuntimeError, fn -> Tenet.finish!(handle) end
        assert error.message == "#{spec}: #{reason}"
        assert Agent.get_and_update(log, &{&1, []}) == [:attached, :drained, :detached]
      end

      marker = Path.join(dir, "called")
      executable(dir, ~s|echo called > "#{marker}"|)

      assert_raise RuntimeError, ~r/Quint encode failed: \{:invalid_event, 2\}\z/, fn ->
        Tenet.replay!([:delta, %{body: "SECRET"}], contract: spec)
      end

      refute File.exists?(marker)
    end
  end

  describe "with the Quint CLI" do
    @describetag :quint

    @queue "test/fixtures/queue.qnt"
    @lifecycle "test/fixtures/lifecycle.qnt"
    @signature "(events: List[(str, List[int])], complete: bool)"
    @duplicate [{:queued, 7}, {:removed, 7}, {:removed, 7}, {:queued, 8}]
    @duplicate_rule "event 3 · only pending prompts can be removed"

    test "a checker without the tenet signature fails its first check", %{
      tmp_dir: dir,
      log: log
    } do
      for {name, body, reason} <- [
            {"absent", "pure val other = 1", ":\n Error [QNT404]: Name 'tenet' not found"},
            {"mistyped", ~s|pure def tenet#{@signature}: (str, int) = ("", 0)|,
             ": :invalid_output"}
          ] do
        spec = Path.join(dir, name <> ".qnt")
        File.write!(spec, "module #{name} { #{body} }")
        handle = observe({log, [:delta]}, using: Recorded, contract: spec)
        error = assert_raise RuntimeError, fn -> Tenet.finish!(handle) end
        assert error.message == "#{spec}: Quint run failed#{reason}"
      end
    end

    test "shared prefix and completion matrix", %{tmp_dir: dir} do
      for contract <- [Queue, @queue] do
        assert :ok = Tenet.replay!([], contract: contract, complete: true)
        assert :ok = Tenet.replay!([{:queued, 7}], contract: contract)

        assert violation([{:queued, 7}], contract: contract, complete: true) =~
                 "completion after event 1 · queue drained"

        for complete <- [false, true] do
          assert violation(@duplicate, contract: contract, complete: complete) =~ @duplicate_rule
        end
      end

      spec = Path.join(dir, "flip.qnt")

      checker =
        &File.write!(spec, "module flip { pure def tenet#{@signature}: (int, str) = #{&1} }")

      checker.(~s|(0, "")|)
      assert :ok = Tenet.replay!([:delta], contract: spec)
      checker.(~s|(-1, "bad start")|)
      assert violation([:delta], contract: spec) =~ "initial state · bad start"
    end

    test "observed and replayed verdicts agree", %{log: log} do
      valid = [{:queued, 7}, {:queued, 8}, {:started, 7}, {:removed, 8}]

      for contract <- [Queue, @queue] do
        options = [using: Recorded, contract: contract, complete: true]
        assert Tenet.finish!(observe({log, valid}, options)) == valid
        handle = observe({log, @duplicate}, options)
        error = assert_raise ExUnit.AssertionError, fn -> Tenet.finish!(handle) end
        assert error.message =~ @duplicate_rule
        assert Tenet.finish!(observe({log, valid}, options)) == valid
      end

      assert :ok =
               Tenet.replay!([:attach, :drain, :detach, :replay],
                 contract: @lifecycle,
                 complete: true
               )

      assert violation([:attach, :drain], contract: @lifecycle, complete: true) =~
               "completion after event 2 · detach required"

      assert violation([:attach, :drain, :detach, :detach, :replay], contract: @lifecycle) =~
               "event 4 · detach once after drain"
    end
  end

  defp executable(dir, body) do
    path = Path.join(dir, "quint")
    File.write!(path, "#!/bin/sh\nset -eu\n" <> body)
    File.chmod!(path, 0o700)
  end

  defp violation(events, opts) do
    error = assert_raise ExUnit.AssertionError, fn -> Tenet.replay!(events, opts) end
    hd(String.split(error.message, "\n"))
  end
end
