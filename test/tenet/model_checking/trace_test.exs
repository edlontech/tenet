defmodule Tenet.ModelChecking.TraceTest do
  use ExUnit.Case, async: true
  alias Tenet.ModelChecking.Trace
  @moduletag :tmp_dir
  @states for x <- ~w(A B C), do: %{"x" => x}
  @data %{"vars" => ["x"], "states" => @states}

  test "external initial state is data, not a simulator walk", %{tmp_dir: dir} do
    big = %{"#bigint" => "1234567890123456789012345"}

    data = %{
      "params" => ["p"],
      "vars" => ["x"],
      "states" => [%{"x" => big, "p" => %{"#map" => [[true, %{"#tup" => []}]]}}]
    }

    path = Path.join(dir, "input")
    File.write!(path, JSON.encode!(data))
    assert {:ok, ^data} = Trace.load(path)

    assert {:ok,
            %{loop_start: nil, cycles: nil, meta: %{}, params: ["p"], states: [%{"x" => ^big}]}} =
             Trace.expand(data, nil)

    for invalid <- [
          %{"vars" => ["x", "x"]},
          %{"params" => ["missing"]},
          %{"states" => []},
          %{"states" => [%{}]},
          %{"loop" => nil},
          %{"loop" => -1},
          %{"loop" => 3}
        ] do
      assert {:error, _} = Trace.validate(Map.merge(@data, invalid))
    end

    for bad <- [
          nil,
          2.5,
          %{"#bigint" => "1e9"},
          %{"#set" => false},
          %{"#map" => [[true]]},
          %{"#tup" => [], "x" => true},
          [%{"#unserializable" => "x"}],
          %{"#unknown" => []}
        ] do
      assert {:error, _} = Trace.validate(%{@data | "states" => [%{"x" => bad}]})
    end
  end

  test "same states different return edge", %{tmp_dir: dir} do
    for {loop, expected} <- [{1, ~w(A B C B C B)}, {2, ~w(A B C C C)}, {0, ~w(A B C A B C A)}] do
      data = Map.merge(@data, %{"loop" => loop, "#meta" => %{"producer" => "other"}})
      path = Path.join(dir, "#{loop}.itf.json")
      assert :ok = Trace.save(path, data, %{})

      assert {:ok,
              %{
                "loop" => ^loop,
                "states" => @states,
                "#meta" => %{"producer" => "other", "tenet" => %{"version" => 1}}
              } = trace} = Trace.load(path)

      assert {:error, :namespace_collision} = Trace.save(path, trace, %{})

      assert {:ok, %{states: states, loop_start: ^loop, cycles: 2, params: []}} =
               Trace.expand(trace, 2)

      assert Enum.map(states, & &1["x"]) == expected
    end

    assert {:error, :too_large} =
             Trace.save(Path.join(dir, "big"), @data, %{
               "label" => String.duplicate("x", 8 * 1024 * 1024)
             })
  end

  test "check the complete expansion before allocating" do
    loop = Map.put(@data, "loop", 0)
    for k <- [nil, -1, 0, 1001], do: assert({:error, _} = Trace.expand(loop, k))
    assert {:error, _} = Trace.expand(@data, 1)
    states = List.duplicate(hd(@states), 3333)
    assert {:ok, %{states: expanded}} = Trace.expand(%{loop | "states" => states}, 3)
    assert length(expanded) == 10_000
    assert {:error, _} = Trace.expand(%{loop | "states" => states}, 4)
  end
end
