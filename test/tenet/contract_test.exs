defmodule Tenet.ContractTest do
  use ExUnit.Case, async: true

  defmodule Pending do
    use Tenet.Contract

    def initial_state, do: nil
    def transition({:queue, id}, nil), do: {:ok, id}
    def transition(:clear, _), do: nil

    def rule_line, do: __ENV__.line + 2

    precondition "same id", {:remove, id}, pending do
      assert {:ok, ^id} = pending
      :skip
    end

    invariant "pending or idle", state do
      is_nil(state) or match?({:ok, _}, state)
    end

    precondition "has id", {:remove, id}, _state do
      id
    end

    completion "idle", state do
      is_nil(state)
    end
  end

  test "checks keep source order and pattern bindings" do
    assert [
             {:precondition, "same id", file, line, same},
             {:invariant, "pending or idle", _, _, valid},
             {:precondition, "has id", _, _, id},
             {:completion, "idle", _, _, idle}
           ] = Pending.__tenet_checks__()

    assert {file, line} == {__ENV__.file, Pending.rule_line()}
    assert same.(:clear, nil) == :skip
    assert same.({:remove, 7}, {:ok, 7}) == {:checked, :skip}
    assert_raise ExUnit.AssertionError, fn -> same.({:remove, 8}, {:ok, 7}) end
    assert id.({:remove, 8}, nil) == {:checked, 8}
    assert valid.(nil, {:ok, 7}) == {:checked, true}
    assert idle.(nil, {:ok, 7}) == {:checked, false}
  end

  test "duplicate names fail at definition" do
    for {name, reason} <- [
          {~s("unique"), "duplicate"},
          {~s(""), "nonempty string literal"},
          {~s("a" <> "b"), "nonempty string literal"}
        ] do
      source = """
      defmodule InvalidContract do
        use Tenet.Contract
        def initial_state, do: nil
        def transition(_, state), do: state
        invariant "unique", _, do: true
        completion #{name}, _, do: true
      end
      """

      error = assert_raise CompileError, fn -> Code.compile_string(source, "invalid.exs") end
      assert error.description =~ reason
      assert Path.basename(error.file) == "invalid.exs"
      assert error.line == 6
    end
  end

  defmodule Limits do
    use Tenet.Contract

    def initial_state, do: 2
    def transition(:inc, n), do: n + 1

    @limit 1
    invariant("strict", n, do: n <= @limit)
    @limit 4
    invariant("relaxed", n, do: n <= @limit)
  end

  test "each property sees module attributes at its declaration" do
    [{_, _, _, _, strict}, {_, _, _, _, relaxed}] = Limits.__tenet_checks__()
    assert strict.(nil, 2) == {:checked, false}
    assert relaxed.(nil, 2) == {:checked, true}
  end

  test "ordinary transition values survive" do
    assert is_nil(Pending.initial_state())
    assert {:ok, 7} = pending = Pending.transition({:queue, 7}, nil)
    assert is_nil(Pending.transition(:clear, pending))
  end
end
