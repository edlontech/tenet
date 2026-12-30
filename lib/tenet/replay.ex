defmodule Tenet.Replay do
  @moduledoc false

  alias Tenet.Failure

  @doc "Validates replay options and returns the contract, completion flag and required preconditions."
  @spec prepare!(keyword()) :: {Tenet.contract(), boolean(), [String.t()]}
  def prepare!(opts) do
    unless Keyword.keyword?(opts), do: raise(ArgumentError, "expected a keyword list")
    opts = Keyword.validate!(opts, [:contract, complete: false, exercises: []])
    complete = opts[:complete]

    unless is_boolean(complete), do: raise(ArgumentError, "expected a boolean for :complete")
    contract = validate_contract!(opts[:contract], opts[:exercises])

    if complete and is_atom(contract) and
         not List.keymember?(contract.__tenet_checks__(), :completion, 0) do
      raise ArgumentError, "#{inspect(contract)} has no completion checks"
    end

    {contract, complete, opts[:exercises]}
  end

  # Rejected before the Quint preflight, which needs the executable.
  defp validate_contract!(path, exercises) when is_binary(path) and exercises != [],
    do: raise(ArgumentError, ":exercises needs a native Tenet.Contract module")

  defp validate_contract!(path, _) when is_binary(path), do: Tenet.Quint.prepare!(path)

  defp validate_contract!(contract, exercises) do
    unless is_atom(contract) and Code.ensure_loaded?(contract) and
             function_exported?(contract, :initial_state, 0) and
             function_exported?(contract, :transition, 2) and
             function_exported?(contract, :__tenet_checks__, 0) do
      raise ArgumentError, "expected :contract to be a Tenet.Contract module"
    end

    preconditions = for {:precondition, name, _, _, _} <- contract.__tenet_checks__(), do: name

    unless is_list(exercises) and exercises -- preconditions == [] do
      raise ArgumentError,
            "expected :exercises to list precondition names of #{inspect(contract)}"
    end

    contract
  end

  @doc "Checks the trace against a prepared native or Quint contract, raising on failure."
  @spec check!(
          Tenet.trace(),
          {Tenet.contract(), boolean()} | {Tenet.contract(), boolean(), [String.t()]}
        ) :: :ok
  def check!(trace, {contract, complete}), do: check!(trace, {contract, complete, []})

  def check!(trace, {path, complete, _}) when is_binary(path) do
    result = Tenet.Quint.check(path, trace, complete)
    finish_quint!(path, trace, complete, result, nil)
  end

  def check!(trace, {contract, complete, exercises}) do
    evaluate(trace, contract, complete, :raise, exercises)
  end

  @doc "Returns the first failed native check without exporting assertion data."
  @spec native_result(Tenet.trace(), module(), boolean()) ::
          :ok
          | {:violation, String.t(), :initial | :event | :completion, pos_integer() | nil}
          | {:error, atom()}
  def native_result(trace, contract, complete) do
    first_violation(trace, contract, complete)
  catch
    _, _ -> {:error, :callback_failed}
  end

  @doc "Returns the first failed native check. A contract error raises as in `check!/2`."
  @spec first_violation(Tenet.trace(), module(), boolean()) ::
          :ok | {:violation, String.t(), :initial | :event | :completion, pos_integer() | nil}
  def first_violation(trace, contract, complete) do
    ref = make_ref()

    try do
      evaluate(trace, contract, complete, ref)
    catch
      :throw, {^ref, result} -> result
    end
  end

  defp evaluate(trace, contract, complete, mode, exercises \\ []) do
    checks = Enum.group_by(contract.__tenet_checks__(), &elem(&1, 0))
    context = %{contract: contract, trace: trace, complete: complete, index: nil, mode: mode}
    initial = callback!(context, :initial_state, [])
    run_checks(checks, :initial, nil, initial, context)

    {final, unmatched} =
      trace
      |> Stream.with_index(1)
      |> Enum.reduce({initial, exercises}, fn {event, index}, {state, unmatched} ->
        step = %{context | index: index}
        matched = run_checks(checks, :precondition, event, state, step)
        next = callback!(step, :transition, [event, state])
        run_checks(checks, :invariant, nil, next, step)
        {next, unmatched -- matched}
      end)

    if complete, do: run_checks(checks, :completion, nil, final, context)
    if unmatched != [], do: unexercised!(contract, unmatched)
    :ok
  end

  # A pattern that matches no event would otherwise pass without ever running.
  defp unexercised!(contract, names) do
    sites =
      for {:precondition, name, file, line, _} <- contract.__tenet_checks__(),
          name in names,
          do: "#{file}:#{line} · #{name}"

    raise ExUnit.AssertionError,
      message: Enum.join(["#{inspect(contract)} · no event matched" | sites], "\n")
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

  defp execution_error!(%{contract: contract, index: index, trace: trace}, stage, error, stack) do
    reason =
      case error do
        %FunctionClauseError{module: ^contract, function: :transition, arity: 2}
        when stage == :transition ->
          event = inspect(Enum.at(trace, index - 1), limit: 12, printable_limit: 96)
          "unhandled event #{index} (#{event}) in transition/2"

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

  # Returns the names of the checks that ran, so a skipped precondition is visible.
  defp run_checks(checks, phase, event, state, context) do
    group = if phase == :initial, do: :invariant, else: phase

    Enum.flat_map(Map.get(checks, group, []), fn {_, name, file, line, check} ->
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

        {:checked, result} when result == :error or elem(result, 0) == :error ->
          position = if context.index, do: " at event #{context.index}", else: ""

          raise "#{inspect(context.contract)}: #{phase} #{name}#{position} returned an error; " <>
                  "fail a check with an assertion, false or nil"

        {:checked, _} ->
          [name]

        _ ->
          []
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
