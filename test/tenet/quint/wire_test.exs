defmodule Tenet.Quint.WireTest do
  use ExUnit.Case, async: true

  alias Tenet.Quint.Wire

  test "the 64 KiB limit includes the whole expression" do
    tail = List.duplicate(:x, 5_955)
    assert {:ok, expression} = Wire.encode([:example | tail], false)
    assert byte_size(expression) == 65_536
    assert {:error, :input_too_large} = Wire.encode([:examples | tail], false)
    large = List.to_tuple([:many | List.duplicate(0, 65_536)])
    assert {:error, :input_too_large} = Wire.encode([large], true)
  end

  test "boundary verdicts" do
    assert Wire.decode("0\n\"\"", 0, false) == :ok
    assert Wire.decode("\n-1\n\"initial\"\n", 0, true) == {:violation, -1, "initial"}
    assert Wire.decode("1\n\"first\"", 3, false) == {:violation, 1, "first"}
    assert Wire.decode("3\n\"last\"", 3, true) == {:violation, 3, "last"}
    assert Wire.decode("4\n\"finish\"", 3, true) == {:violation, 4, "finish"}
    assert Wire.decode("1\n\"finish\"", 0, true) == {:violation, 1, "finish"}

    for {result, complete} <- [
          {"-2\n\"bad\"", false},
          {"4\n\"finish\"", false},
          {"5\n\"bad\"", true},
          {"0\n\"bad\"", true},
          {"-1\n\"\"", true},
          {"1\n\"\"", false},
          {"4\n\"\"", true}
        ] do
      assert {:error, _} = Wire.decode(result, 3, complete)
    end
  end

  test "search positions include initialization but not completion" do
    for reason <- [:invalid_model, :inconclusive] do
      label = "tenet:#{reason}"
      decode = fn n -> Wire.decode(~s|#{n}\n"#{label}"|, 3, true) end
      assert decode.(-2) == {:error, {:search, {reason, 0}}}
      assert decode.(-5) == {:error, {:search, {reason, 3}}}
      assert decode.(-1) == {:violation, -1, label}
      assert decode.(3) == {:violation, 3, label}
      assert {:error, :invalid_verdict} = decode.(-6)

      for n <- ["-02", "-0", String.duplicate("9", 5000)],
          do: assert({:error, :invalid_output} = decode.(n))
    end

    for data <- [
          ~s|-2\n"inconclusive"|,
          ~s|-2\n"tenet:inconclusive"extra|,
          ~s|-2\n"tenet:invalid_model|
        ] do
      assert Wire.decode(data, 0, true) in [{:error, :invalid_output}, {:error, :invalid_verdict}]
    end
  end

  test "trailing output invalidates the verdict" do
    for output <- [
          "0\n\"\"\nextra",
          "Error: ENOENT\n0\n\"\"",
          "0\n\"\"\n0\n\"\"",
          "0\n\"\" false",
          "(0, \"\")",
          "0 \"\"",
          "0",
          "\"\"",
          "",
          "0\nnull",
          "1\n[\"wrapped\"]",
          "1\n\"unclosed",
          "1\n\"bad\\escape\"",
          <<49, 10, 34, 255, 34>>,
          "0.0\n\"\"",
          "-0\n\"\"",
          "+0\n\"\"",
          "00\n\"\"",
          "\v0\n\"\""
        ] do
      assert {:error, _} = Wire.decode(output, 1, false)
    end

    output = " \r\n\t1 \r\n " <> ~S|"bad \"id\" λ"| <> "\r\n"
    assert Wire.decode(output, 1, false) == {:violation, 1, ~s|bad "id" λ|}
  end

  test "the response cap applies before whitespace removal" do
    full = String.duplicate(" ", 65_532) <> "0\n\"\""
    assert :ok = Wire.decode(full, 0, false)
    assert {:error, :output_too_large} = Wire.decode(full <> "\n", 0, false)
  end

  test "atom tags retain their names even when string interpolation would erase them" do
    assert Wire.encode([nil, {nil, 7}], true) ==
             {:ok, ~s|tenet([("nil", []), ("nil", [7])], true)|}
  end

  test "only the agreed wire subset" do
    assert Wire.encode([], false) == {:ok, "tenet([], false)"}

    events = [
      :delta,
      {:queued, 7},
      {:queued, 7},
      {:retry_2, -9_007_199_254_740_991, 9_007_199_254_740_991}
    ]

    assert Wire.encode(events, true) ==
             {:ok,
              ~s|tenet([("delta", []), ("queued", [7]), ("queued", [7]), ("retry_2", [-9007199254740991, 9007199254740991])], true)|}

    for bad <- [
          "raw",
          7,
          %{},
          [:queued],
          {},
          {:queued},
          {"queued", 7},
          :Upper,
          :_private,
          :"ok\n",
          :"a\"b",
          :café,
          {:retry, 1, 2.0},
          {:queued, :id},
          {:queued, -9_007_199_254_740_992},
          {:queued, 9_007_199_254_740_992}
        ] do
      assert Wire.encode([:ok, {:queued, 1}, bad, :Bad], false) == {:error, {:invalid_event, 3}}
    end
  end
end
