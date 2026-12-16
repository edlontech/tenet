defmodule Tenet.Quint.CLI do
  @moduledoc """
  Internal transport for trusted local Quint 0.35.0 models on Unix.

  Sends the codec's expression on stdin, not in command arguments. One
  10-second deadline covers the invocation and at most 64 KiB of combined
  stdout and stderr is returned. The Rust evaluator must stay in the CLI's
  process group so it can be terminated with its parent.
  """

  alias Tenet.Quint.Wire

  @keywords ~W(_ module const var assume type val def pure action run temporal nondet int str bool
               all any if else false true and or iff implies leadsTo match import export)

  @timeout 10_000
  @max_output 64 * 1024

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
  def run(path, expression), do: run(path, expression, @timeout)

  @doc false
  def run(path, expression, timeout)
      when is_binary(expression) and is_integer(timeout) and timeout > 0 do
    with {:ok, path, command} <- preflight(path) do
      args = ["repl", "-q", "--backend=rust", "-r", path <> "::" <> Path.basename(path, ".qnt")]
      input = ["val tenetResult = ", expression, "\ntenetResult._1\ntenetResult._2\n.exit\n"]
      owner = self()
      deadline = System.monotonic_time(:millisecond) + timeout

      # Isolate port messages from ExUnit, including late data after an overflow.
      {pid, ref} =
        spawn_monitor(fn ->
          monitor = Process.monitor(owner)
          result = execute(command, args, input, monitor, deadline)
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
  end

  defp execute(command, args, input, owner, deadline) do
    Process.flag(:trap_exit, true)

    port =
      Port.open({:spawn_executable, command}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: args
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)

    try do
      if Port.command(port, input, [:nosuspend]) do
        collect(port, owner, deadline, "")
      else
        {:error, :write_failed}
      end
    after
      # OTP starts a Unix port in its own group. Closing stdin alone can orphan the Rust evaluator.
      System.cmd("/bin/kill", ["-KILL", "--", "-#{pid}"], stderr_to_stdout: true)
    end
  rescue
    _ -> {:error, :checker_failed}
  end

  defp collect(port, owner, deadline, output) do
    left = deadline - System.monotonic_time(:millisecond)

    if left <= 0 do
      {:error, :timeout}
    else
      receive do
        {^port, {:data, data}} when byte_size(data) + byte_size(output) > @max_output ->
          {:error, :output_too_large}

        {^port, {:data, data}} ->
          collect(port, owner, deadline, output <> data)

        {^port, {:exit_status, 0}} ->
          projections(output)

        {^port, {:exit_status, status}} ->
          {:error, {:exit_status, status}}

        {:EXIT, ^port, _} ->
          {:error, :port_closed}

        {:DOWN, ^owner, :process, _, _} ->
          {:error, :owner_down}
      after
        left -> {:error, :timeout}
      end
    end
  end

  # The REPL also prints load failures on stdout and can still exit zero.
  defp projections(output) do
    with {:ok, _, _} <- Wire.projections(output), do: {:ok, output}
  end

  defp validate_spec(path) do
    stem = Path.basename(path, ".qnt")

    cond do
      Path.extname(path) != ".qnt" or String.contains?(path, ["::", "\0", "\n", "\r"]) ->
        {:error, :invalid_path}

      stem in @keywords or not Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*\z/, stem) ->
        {:error, :invalid_module}

      not File.regular?(path) ->
        {:error, :not_a_file}

      true ->
        check_binding(path)
    end
  end

  defp check_binding(path) do
    # The caller selects a trusted local model, not an uploaded file. Absolute paths are allowed.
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
      not match?({:unix, _}, :os.type()) or not File.regular?("/bin/kill") ->
        {:error, :unsupported_platform}

      command = System.find_executable("quint") ->
        {:ok, command}

      true ->
        {:error, :quint_not_found}
    end
  end
end
