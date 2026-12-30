defmodule Tenet.Quint.LibraryTest do
  use ExUnit.Case, async: true
  @moduletag :quint

  for path <- Path.wildcard("quint/**/*_test.qnt") do
    test path do
      {output, status} =
        System.cmd("quint", ["test", unquote(path), "--backend=rust"], stderr_to_stdout: true)

      assert status == 0, output
    end
  end
end
