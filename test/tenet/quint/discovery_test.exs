defmodule Tenet.Quint.DiscoveryTest do
  use ExUnit.Case, async: true
  alias Tenet.Quint.Discovery, as: Codec
  @rule [1, 4, 0, 1, 0, 1]
  @ctx %{op: 3, batch: 9, n: 2, rules: [@rule], groups: %{8 => {2, false}, 9 => {1, false}}}
  @reply [[1, 3, 9, 1, 2], [1, 1, 1, 0, 0, 9, 1], [-1, 3, 9, 1, 2]]

  test "whole request and combined output are bounded" do
    tail = List.duplicate(0, 32758)
    assert {:ok, input} = Codec.encode([[10 | tail]])
    assert byte_size(input) == 65536
    assert {:error, _} = Codec.encode([[100 | tail]])
    assert {:error, _} = Codec.encode([[".exit"]])
    good = JSON.encode!(@reply) |> String.pad_trailing(65536)
    assert {:ok, _} = Codec.decode(good, @ctx)
    assert {:error, _} = Codec.decode(good <> " ", @ctx)
    assert Codec.reply_bound(%{@ctx | rules: List.duplicate(@rule, 1000)}) > 65536
  end

  test "exit zero is not evidence" do
    good = JSON.encode!(@reply)

    for invalid <- ["SECRET\n" <> good, good <> "!", String.replace_suffix(good, "]", ""), "[]"] do
      assert {:error, {:decode, :invalid_frame}} = Codec.decode(invalid, @ctx)
    end

    for row <- [
          [2, 1, 1, 0, 0, 9, 1],
          [1, 1.0, 1, 0, 0, 9, 1],
          [1, 2, 1, 0, 0, 9, 1],
          [1, 1, 1, 0, 0, 9, 2],
          [1, 1, 1, 0, 0, 3, 1]
        ] do
      assert {:error, _} = Codec.decode(JSON.encode!(List.replace_at(@reply, 1, row)), @ctx)
    end

    for i <- [0, 1, 2, 3, 4], j <- [0, 2] do
      assert {:error, _} =
               Codec.decode(
                 JSON.encode!(List.update_at(@reply, j, &List.replace_at(&1, i, 42))),
                 @ctx
               )
    end

    for ids <- [[1, 1], [2, 1]] do
      frame = [[1, 4, 8, 2, 2], [hd(ids), 1], [List.last(ids), 1], [-1, 4, 8, 2, 2]]

      assert {:error, _} =
               Codec.decode(JSON.encode!(frame), %{op: 4, batch: 8, n: 2, ids: [1, 2]})
    end
  end

  @tag :quint
  test "all four operations through the installed entry" do
    schema = [[0, 0, 0, 2], [4]]
    assert {:ok, [[2]]} = Codec.call(schema, %{op: 1, batch: 7, n: 0})

    assert {:ok, [@rule]} =
             Codec.call(schema ++ [[0, 1]], %{
               op: 2,
               batch: 8,
               n: 0,
               ids: [1],
               widths: hd(schema),
               families: [4]
             })

    assert {:ok, [[1, 1, 1, 0, 0, 9, 1]]} =
             Codec.call([@rule, [8, 0, 2, 0, 1], [9, 0, 1, 1]], @ctx)

    assert {:ok, [[1, 2]]} =
             Codec.call([[0], @rule, [999, 1, 0, 0, 999, 2]], %{
               op: 4,
               batch: 10,
               n: 1000,
               ids: [1]
             })
  end
end
