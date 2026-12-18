defmodule Tenet.Observation do
  @moduledoc false

  alias Tenet.Replay

  @doc "Attaches the adapter and registers a fallback check when the test exits."
  @spec observe(term(), keyword()) :: reference()
  def observe(subject, opts) do
    unless Keyword.keyword?(opts), do: raise(ArgumentError, "expected a keyword list")
    {adapter, opts} = Keyword.pop_first(opts, :using)
    prepared = Replay.prepare!(opts)

    unless is_atom(adapter) and Code.ensure_loaded?(adapter) and
             Enum.all?([:attach, :drain, :detach], &function_exported?(adapter, &1, 1)) do
      raise ArgumentError, "expected :using to be a Tenet.Adapter module"
    end

    # ExUnit 1.20 also provides a supervisor to setup_all, but only labels individual tests.
    if is_nil(Process.get_label()) or ExUnit.fetch_test_supervisor() == :error do
      raise ArgumentError, "observe requires a test or per-test setup, not setup_all"
    end

    case invoke(adapter, :attach, subject) do
      {:ok, token} -> register!({adapter, token, prepared})
      {:error, reason} -> raise "observation attach failed: #{reason}"
    end
  end

  defp register!({adapter, token, _} = registration) do
    handle = make_ref()
    ExUnit.Callbacks.on_exit(handle, fn -> finalize!(registration) end)
    Process.put({__MODULE__, handle}, registration)
    handle
  catch
    kind, reason ->
      case bounded_call(adapter, :detach, token) do
        :ok ->
          :erlang.raise(kind, reason, __STACKTRACE__)

        {:error, cleanup} ->
          raise "observation registration failed (#{kind}); detach failed: #{cleanup}"
      end
  end

  @doc "Consumes the caller's handle, drains and detaches the adapter, then checks the events."
  @spec finish!(reference()) :: Tenet.trace()
  def finish!(handle) do
    registration = Process.delete({__MODULE__, handle})

    unless registration,
      do: raise(ArgumentError, "unknown, foreign or already finished observation")

    ExUnit.Callbacks.on_exit(handle, fn -> :ok end)
    finalize!(registration)
  end

  defp finalize!({adapter, token, prepared}) do
    capture = validate_trace(bounded_call(adapter, :drain, token))
    cleanup = bounded_call(adapter, :detach, token)

    case {capture, cleanup} do
      {{:ok, events}, :ok} ->
        Replay.check!(events, prepared)
        events

      {{:error, primary}, {:error, secondary}} ->
        raise "observation drain failed: #{primary}; detach failed: #{secondary}"

      {{:error, reason}, :ok} ->
        raise "observation drain failed: #{reason}"

      {_, {:error, reason}} ->
        raise "observation detach failed: #{reason}"
    end
  end

  defp validate_trace({:error, _} = error), do: error
  defp validate_trace({:ok, []}), do: {:error, "empty capture"}

  defp validate_trace({:ok, events} = result) do
    cond do
      not is_list(events) or List.improper?(events) ->
        {:error, "expected a proper list of events"}

      length(events) > 1_000 ->
        {:error, "overflow (limit 1000)"}

      true ->
        result
    end
  end

  defp bounded_call(adapter, stage, token) do
    case Task.Supervisor.start_link() do
      {:ok, supervisor} -> run_worker(supervisor, adapter, stage, token)
      {:error, _} -> {:error, "could not start adapter supervisor"}
    end
  end

  defp run_worker(supervisor, adapter, stage, token) do
    task = Task.Supervisor.async_nolink(supervisor, fn -> invoke(adapter, stage, token) end)

    case Task.yield(task, 5_000) do
      {:ok, result} ->
        result

      {:exit, _} ->
        {:error, "worker exited"}

      nil ->
        Task.shutdown(task, :brutal_kill)
        {:error, "timeout after 5000 ms"}
    end
  after
    Supervisor.stop(supervisor)
  end

  defp invoke(adapter, stage, arg) do
    case apply(adapter, stage, [arg]) do
      {:ok, _} = result when stage != :detach -> result
      :ok when stage == :detach -> :ok
      {:error, reason} -> {:error, inspect(reason, limit: 5, printable_limit: 100)}
      _ -> {:error, "invalid adapter response"}
    end
  rescue
    error -> {:error, "raised #{inspect(error.__struct__)}"}
  catch
    :exit, {reason, _} when is_atom(reason) -> {:error, "exit: #{inspect(reason)}"}
    kind, reason when is_atom(reason) -> {:error, "#{kind}: #{inspect(reason)}"}
    kind, _ -> {:error, to_string(kind)}
  end
end
