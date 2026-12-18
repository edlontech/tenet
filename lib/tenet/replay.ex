defmodule Tenet.Replay do
  @moduledoc false

  alias Tenet.Failure

  @doc "Validates replay options and returns the prepared contract and completion flag."
  @spec prepare!(keyword()) :: {Tenet.contract(), boolean()}
  def prepare!(opts) do
    unless Keyword.keyword?(opts), do: raise(ArgumentError, "expected a keyword list")
    opts = Keyword.validate!(opts, [:contract, complete: false])
    complete = opts[:complete]

    unless is_boolean(complete), do: raise(ArgumentError, "expected a boolean for :complete")
    contract = validate_contract!(opts[:contract])

    if complete and is_atom(contract) and
         not List.keymember?(contract.__tenet_checks__(), :completion, 0) do
      raise ArgumentError, "#{inspect(contract)} has no completion checks"
    end

    {contract, complete}
  end

  defp validate_contract!(path) when is_binary(path), do: Tenet.Quint.prepare!(path)

  defp validate_contract!(contract) do
    unless is_atom(contract) and Code.ensure_loaded?(contract) and
             function_exported?(contract, :initial_state, 0) and
             function_exported?(contract, :transition, 2) and
             function_exported?(contract, :__tenet_checks__, 0) do
      raise ArgumentError, "expected :contract to be a Tenet.Contract module"
    end

    contract
  end

  @doc "Checks the trace against a prepared native or Quint contract, raising on failure."
  @spec check!(Tenet.trace(), {Tenet.contract(), boolean()}) :: :ok
  def check!(trace, {path, complete}) when is_binary(path) do
    result = Tenet.Quint.check(path, trace, complete)
    finish_quint!(path, trace, complete, result, nil)
  end

  def check!(trace, {contract, complete}) do
    evaluate(trace, contract, complete, :raise)
  end

  @doc "Returns the first failed native check without exporting assertion data."
  @spec native_result(Tenet.trace(), module(), boolean()) ::
          :ok
          | {:violation, String.t(), :initial | :event | :completion, pos_integer() | nil}
          | {:error, atom()}
  def native_result(trace, contract, complete) do
    ref = make_ref()

    try do
      evaluate(trace, contract, complete, ref)
    catch
      :throw, {^ref, result} -> result
      _, _ -> {:error, :callback_failed}
    end
  end

  defp evaluate(trace, contract, complete, mode) do
    checks = Enum.group_by(contract.__tenet_checks__(), &elem(&1, 0))
    context = %{contract: contract, trace: trace, complete: complete, index: nil, mode: mode}
    initial = callback!(context, :initial_state, [])
    run_checks(checks, :initial, nil, initial, context)

    final =
      Enum.reduce(Stream.with_index(trace, 1), initial, fn {event, index}, state ->
        step = %{context | index: index}
        run_checks(checks, :precondition, event, state, step)
        next = callback!(step, :transition, [event, state])
        run_checks(checks, :invariant, nil, next, step)
        next
      end)

    if complete, do: run_checks(checks, :completion, nil, final, context)
    :ok
  end

  @doc "Raises from an existing checker result, without running Quint again."
  @spec finish_quint!(Path.t(), Tenet.trace(), boolean(), Tenet.Quint.result(), map() | nil) ::
          :ok
  def finish_quint!(_, _, _, :ok, _), do: :ok

  def finish_quint!(path, trace, complete, {:violation, index, rule}, context) do
    {phase, index} =
      cond do
        index == -1 -> {:initial, nil}
        index > length(trace) -> {:completion, nil}
        true -> {:event, index}
      end

    Failure.raise_assertion!(%{
      contract: path,
      rule: rule,
      phase: phase,
      index: index,
      trace: trace,
      complete: complete,
      scenario: context
    })
  end

  def finish_quint!(path, _, _, {:error, {:search, {reason, i}}}, context) do
    position = if i == 0, do: "initialization", else: "event #{i}"
    raise "#{path}: Quint search #{reason} at #{position}#{campaign(context)}"
  end

  def finish_quint!(path, _, _, {:error, {stage, {:quint, diagnostic}}}, context) do
    raise "#{path}: Quint #{stage} failed#{campaign(context)}:\n#{diagnostic}"
  end

  def finish_quint!(path, _, _, {:error, {stage, reason}}, context) do
    raise "#{path}: Quint #{stage} failed: #{inspect(reason)}#{campaign(context)}"
  end

  defp campaign(nil), do: ""
  defp campaign(context), do: " · seed #{context.seed} · sample #{context.sample}"

  defp callback!(context, callback, args) do
    apply(context.contract, callback, args)
  rescue
    error -> execution_error!(context, callback, error, __STACKTRACE__)
  end

  defp execution_error!(%{contract: contract, index: index}, stage, error, stack) do
    reason =
      case error do
        %FunctionClauseError{module: ^contract, function: :transition, arity: 2}
        when stage == :transition ->
          "unhandled event #{index} in transition/2"

        _ ->
          position = if index, do: " at event #{index}", else: ""
          "#{stage}#{position} raised #{inspect(error.__struct__)}"
      end

    # Function-clause frames can contain the event and the entire state.
    frames =
      Enum.map(stack, fn
        {module, fun, args, info} when is_list(args) -> {module, fun, length(args), info}
        frame -> frame
      end)

    reraise "#{inspect(contract)}: #{reason}", frames
  end

  defp run_checks(checks, phase, event, state, context) do
    group = if phase == :initial, do: :invariant, else: phase

    Enum.each(Map.get(checks, group, []), fn {_, name, file, line, check} ->
      try do
        check.(event, state)
      rescue
        assertion in ExUnit.AssertionError ->
          violation!(context, phase, name, {file, line}, assertion)

        error ->
          execution_error!(context, "#{phase} #{name}", error, __STACKTRACE__)
      else
        {:checked, result} when result in [false, nil] ->
          violation!(context, phase, name, {file, line}, %ExUnit.AssertionError{})

        _ ->
          :ok
      end
    end)
  end

  @spec violation!(
          map(),
          atom(),
          String.t(),
          {String.t(), pos_integer()},
          ExUnit.AssertionError.t()
        ) ::
          no_return()
  defp violation!(%{mode: ref, index: index}, phase, name, _, _) when is_reference(ref) do
    throw({ref, {:violation, name, if(index, do: :event, else: phase), index}})
  end

  defp violation!(context, phase, name, location, assertion) do
    Failure.raise_assertion!(
      Map.merge(context, %{phase: phase, rule: name, location: location, assertion: assertion})
    )
  end
end
