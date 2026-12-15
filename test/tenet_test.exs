defmodule TenetTest do
  use ExUnit.Case
  doctest Tenet

  test "greets the world" do
    assert Tenet.hello() == :world
  end
end
