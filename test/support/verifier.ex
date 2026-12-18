defmodule Tenet.TestVerifier do
  @moduledoc false
  import ExUnit.Callbacks

  def install(%{tmp_dir: dir}) do
    path = System.fetch_env!("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)
    System.put_env("PATH", dir)
    executable = Path.join(dir, "quint")

    File.write!(executable, ~S"""
    #!/bin/sh
    dir=${0%/*}
    for arg; do
      case $arg in
        --out=*) /bin/cp "$dir/result" "${arg#*=}";;
        --out-itf=*) if test -f "$dir/itf"; then /bin/cp "$dir/itf" "${arg#*=}"; fi;;
        *) echo "$arg" >> "$dir/args";;
      esac
    done
    read -r code < "$dir/code"
    exit "$code"
    """)

    File.chmod!(executable, 0o700)
    :ok
  end

  def respond(dir, code, result, itf \\ nil) do
    File.write!(Path.join(dir, "result"), JSON.encode!(result))
    File.write!(Path.join(dir, "code"), "#{code}\n")

    if itf,
      do: File.write!(Path.join(dir, "itf"), if(is_binary(itf), do: itf, else: JSON.encode!(itf)))
  end
end
