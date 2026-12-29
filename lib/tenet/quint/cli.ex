defmodule Tenet.Quint.CLI do
  @moduledoc """
  Internal transport for trusted local Quint 0.35.0 models on Unix.

  Sends the codec's expression on stdin, not in command arguments. At most
  64 KiB of combined stdout and stderr is returned. The Rust evaluator must
  stay in the CLI's process group so it can be terminated with its parent.

  A check or simulation has no deadline of its own. The CLI is killed when the calling
  process exits, so ExUnit's test timeout bounds it.

  A failure that printed a Quint error returns `{:quint, text}` with the first error
  block. The model line is kept unless it shows Tenet's input, which holds the events.

  The checker runs under the `:erlexec` application, which also stops it when
  the VM dies. `:erlexec` needs `SHELL` set and extra options to run as root.
  """

  alias Tenet.ModelChecking.Artifact
  alias Tenet.Quint.Wire

  @max_output 64 * 1024
  @error ~r/^\s*Error \[QNT\d+\]/

  @doc "Resolves a trusted local specification without starting Quint."
  @spec prepare(Path.t()) :: {:ok, Path.t()} | {:error, term()}
  def prepare(path) do
    with {:ok, absolute, _command} <- preflight(path), do: {:ok, absolute}
  end

  defp preflight(path) when is_binary(path) do
    path = Path.expand(path)

    with :ok <- validate_spec(path),
         {:ok, command} <- executable() do
      {:ok, path, command}
    end
  end

  defp preflight(_), do: {:error, :invalid_path}

  @doc "Runs one trusted Wire.encode/2 expression through the quiet Rust REPL."
  @spec run(Path.t(), String.t()) :: {:ok, binary()} | {:error, term()}
  def run(path, expression) when is_binary(expression) do
    with {:ok, path, command} <- preflight(path) do
      args = ["repl", "-q", "--backend=rust", "-r", path <> "::" <> Path.basename(path, ".qnt")]
      input = ["val tenetResult = ", expression, "\ntenetResult._1\ntenetResult._2\n.exit\n"]
      with {:ok, output} <- invoke(command, args, input), do: projections(output)
    end
  end

  @doc """
  Runs one simulation, or the named `test:` run, which has no `mbt::` variables.
  Exit zero says nothing about the generated files or their verdicts.
  """
  @spec generate(Path.t(), Path.t(), keyword()) :: :ok | {:error, term()}
  def generate(path, dir, opts) do
    with {:ok, path, command} <- preflight(path) do
      seed = "--seed=#{opts[:seed]}"

      args =
        case opts[:test] do
          nil ->
            [
              "run",
              path,
              "--backend=rust",
              "--n-threads=1",
              "--mbt",
              seed,
              "--max-samples=#{opts[:samples]}",
              "--n-traces=#{opts[:samples]}",
              "--max-steps=#{opts[:steps]}"
            ]

          test ->
            ["test", path, "--backend=rust", seed, "--max-samples=1", "--match=^#{test}$"]
        end

      out = "--out-itf=#{Path.join(dir, "walk_{seq}.itf.json")}"
      with {:ok, _} <- invoke(command, args ++ [out], nil), do: :ok
    end
  end

  @entry Path.expand("../../../quint/discovery/discovery.qnt", __DIR__)
  @doc false
  @spec entry() :: Path.t()
  def entry, do: @entry

  @doc "Runs one validated numeric `batch(...)` request against the bundled discovery entry."
  @spec batch(Path.t(), binary()) :: {:ok, binary()} | {:error, atom()}
  def batch(@entry, input) when byte_size(input) <= @max_output do
    with true <- Regex.match?(~r/\Abatch\([\[\]0-9,\-]+\)\n\.exit\n\z/, input),
         {:ok, path, command} <- preflight(@entry),
         {:ok, _} = result <-
           invoke(command, ["repl", "-q", "--backend=rust", "-r", path <> "::discovery"], input) do
      result
    else
      # Payload-free causes the caller can repair. Everything else stays suppressed.
      {:error, reason}
      when reason in [:quint_not_found, :erlexec_not_running, :unsupported_platform] ->
        {:error, reason}

      _ ->
        {:error, :batch_failed}
    end
  end

  def batch(_, _), do: {:error, :invalid_input}

  @doc "Runs one verification with validated flags, retaining the stage on nonzero exits."
  @spec verify(Path.t(), [String.t()]) ::
          {:ok, {non_neg_integer(), map(), :missing | {:ok, map()} | {:error, atom()}}}
          | {:error, {atom(), atom()}}
  def verify(path, args) do
    with true <-
           is_binary(path) and Path.extname(path) == ".qnt" and
             not String.contains?(path, ["\0", "\n", "\r"]),
         absolute = Path.expand(path),
         true <- File.regular?(absolute),
         {:ok, command} <- executable(),
         {:ok, _} = result <- invoke(command, ["verify", absolute | args], :verify) do
      result
    else
      false -> {:error, {:model, :invalid_path}}
      {:error, reason} when is_atom(reason) -> {:error, {:transport, reason}}
      _ -> {:error, {:transport, :checker_failed}}
    end
  end

  defp invoke(command, args, input) do
    owner = self()

    # Isolate checker messages from ExUnit, including late data after an overflow.
    {pid, ref} =
      spawn_monitor(fn ->
        monitor = Process.monitor(owner)
        result = worker(command, args, input, monitor)
        send(owner, {self(), result})
      end)

    receive do
      {^pid, result} ->
        Process.demonitor(ref, [:flush])
        result

      {:DOWN, ^ref, :process, ^pid, _} ->
        {:error, :checker_failed}
    end
  end

  # Tenet generates the directory name and only cleans up a directory it created.
  # sobelow_skip ["Traversal.FileModule"]
  defp worker(command, args, :verify, owner) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "tenet-verify-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    with :ok <- File.mkdir(dir) do
      try do
        out = Path.join(dir, "result.json")
        itf = Path.join(dir, "trace.itf.json")
        argv = args ++ ["--out=#{out}", "--out-itf=#{itf}"]

        with :ok <- File.chmod(dir, 0o700),
             {:ok, code, _} <- execute(command, argv, :eof, owner, cd: dir),
             {:ok, stage} <- Artifact.read(out) do
          trace =
            case Artifact.read(itf) do
              {:error, :enoent} -> :missing
              result -> result
            end

          {:ok, {code, stage, trace}}
        end
      after
        File.rm_rf(dir)
      end
    end
  end

  defp worker(command, args, input, owner) do
    case execute(command, args, input, owner) do
      {:ok, 0, output} -> {:ok, output}
      {:ok, code, output} -> {:error, quint_error(output) || {:exit_status, code}}
      error -> error
    end
  end

  defp execute(command, args, input, owner, extra \\ []) do
    options = [:stdin, :stdout, {:stderr, :stdout}, :monitor, {:group, 0}, :kill_group] ++ extra

    with {:ok, _pid, os_pid} <- :exec.run([command | args], options) do
      try do
        case input do
          nil -> :ok
          :eof -> :exec.send(os_pid, :eof)
          data -> :exec.send(os_pid, IO.iodata_to_binary(data))
        end

        collect(os_pid, owner, "")
      after
        # Refused once the CLI has exited. Either way erlexec then stops the rest of its group.
        :exec.kill(os_pid, :sigkill)
      end
    end
  rescue
    _ -> {:error, :checker_failed}
  end

  defp collect(os_pid, owner, output) do
    receive do
      {:stdout, ^os_pid, data} when byte_size(data) + byte_size(output) > @max_output ->
        {:error, :output_too_large}

      {:stdout, ^os_pid, data} ->
        collect(os_pid, owner, output <> data)

      {:DOWN, ^os_pid, :process, _, :normal} ->
        {:ok, 0, output}

      {:DOWN, ^os_pid, :process, _, {:exit_status, status}} ->
        case :exec.status(status) do
          {:status, code} -> {:ok, code, output}
          {:signal, signal, _core} -> {:error, {:signal, signal}}
        end

      {:DOWN, ^os_pid, :process, _, _} ->
        {:error, :port_closed}

      {:DOWN, ^owner, :process, _, _} ->
        {:error, :owner_down}
    end
  end

  # The REPL also prints load failures on stdout and can still exit zero.
  defp projections(output) do
    case Wire.projections(output) do
      {:ok, _, _} -> {:ok, output}
      {:error, reason} -> {:error, quint_error(output) || reason}
    end
  end

  # The block ends at the caret, before the REPL call that repeats the events. State dumps
  # come before it. Every line Tenet sends names the reserved `tenetResult`, so a snippet
  # showing it would show the events, even when the REPL joins it to the model's last line.
  defp quint_error(output) do
    case Enum.drop_while(String.split(output, "\n"), &(not (&1 =~ @error))) do
      [] ->
        nil

      [error | rest] ->
        block = Enum.take_while(rest, &(not (&1 =~ @error)))
        caret = Enum.find_index(block, &(&1 =~ ~r/^\s*\^+\s*$/))
        snippet = if caret, do: Enum.take(block, caret + 1), else: []

        snippet =
          if Enum.any?(snippet, &String.contains?(&1, "tenetResult")), do: [], else: snippet

        {:quint, [error | snippet] |> Enum.join("\n") |> String.slice(0, 2048)}
    end
  end

  defp validate_spec(path) do
    stem = Path.basename(path, ".qnt")

    cond do
      Path.extname(path) != ".qnt" or String.contains?(path, ["::", "\0", "\n", "\r"]) ->
        {:error, :invalid_path}

      not Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*\z/, stem) ->
        {:error, :invalid_module}

      not File.regular?(path) ->
        {:error, :not_a_file}

      true ->
        check_binding(path)
    end
  end

  # The caller selects a trusted local model, not an uploaded file. Absolute paths are allowed.
  # sobelow_skip ["Traversal.FileModule"]
  defp check_binding(path) do
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.read(path) do
      {:ok, source} ->
        code = Regex.replace(~r{"[^"]*"|//[^\n]*|/\*.*?\*/}s, source, " ")
        if Regex.match?(~r/\btenetResult\b/, code), do: {:error, :reserved_name}, else: :ok

      {:error, reason} ->
        {:error, {:read, reason}}
    end
  end

  defp executable do
    cond do
      not match?({:unix, _}, :os.type()) ->
        {:error, :unsupported_platform}

      Process.whereis(:exec) == nil ->
        {:error, :erlexec_not_running}

      command = System.find_executable("quint") ->
        {:ok, command}

      true ->
        {:error, :quint_not_found}
    end
  end
end
