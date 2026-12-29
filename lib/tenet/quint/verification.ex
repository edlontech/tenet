defmodule Tenet.Quint.Verification do
  @moduledoc false
  alias Tenet.Quint.CLI

  @owned ~W(input main init step backend max-steps random-transitions invariant invariants temporal observation
            observations search-observations inductive-invariant synthesize-invariant proofs out out-itf help version)
  @invalid {:error, {:options, :invalid_query}}

  @doc "Runs one Quint query and returns the verdict separately from the ITF trace result."
  @spec run(Path.t(), {atom(), String.t()}, keyword()) ::
          {:ok, {map(), term()}} | {:error, {atom(), atom()}}
  def run(path, {type, label} = query, opts) when type in [:invariant, :temporal, :observation] do
    with true <- name?(label) and label not in ["true", "false"],
         {:ok, flags} <-
           Keyword.validate(opts, [:main, :init, :step, :backend, :max_steps, :quint]),
         true <- Enum.all?(flags, &valid?/1),
         {:ok, {code, stage, itf}} <- CLI.verify(path, argv(query, flags)) do
      fields = describe(query, flags)
      main = Map.get(stage, "main", fields.main)

      if main == fields.main or (fields.main == :unknown and name?(main)) do
        {:ok, {Map.merge(%{fields | main: main}, decode(query, code, stage)), itf}}
      else
        {:ok, {Map.merge(fields, ambiguous()), itf}}
      end
    else
      {:error, {_, _}} = error -> error
      _ -> @invalid
    end
  end

  def run(_, _, _), do: @invalid

  defp name?(s), do: is_binary(s) and Regex.match?(~r/\A[A-Za-z_]\w*(::[A-Za-z_]\w*)*\z/, s)
  defp valid?({:max_steps, n}), do: is_integer(n) and n >= 0

  defp valid?({:backend, b}) when is_atom(b) and not is_nil(b) and not is_boolean(b),
    do: valid?({:backend, to_string(b)})

  defp valid?({:backend, b}), do: is_binary(b) and Regex.match?(~r/\A[\w][\w.-]*\z/, b)
  defp valid?({:quint, extras}), do: proper_list?(extras) and Enum.all?(extras, &extra?/1)
  defp valid?({_, s}), do: name?(s)

  defp proper_list?(values), do: is_list(values) and not List.improper?(values)

  defp extra?({key, value}) when is_binary(key) do
    values = List.wrap(value)

    Regex.match?(~r/\A[a-z][a-z0-9]+(-[a-z0-9]+)*\z/, key) and
      String.replace_leading(key, "no-", "") not in @owned and
      values != [] and proper_list?(values) and Enum.all?(values, &scalar?/1)
  end

  defp extra?(_), do: false

  defp scalar?(s) when is_binary(s),
    do:
      String.valid?(s) and s != "" and not String.starts_with?(s, "-") and
        not String.contains?(s, ["\0", "\n", "\r"])

  defp scalar?(v), do: is_boolean(v) or is_number(v)

  defp argv({type, label}, opts) do
    isolation = if type == :invariant, do: [], else: ["--no-invariant"]

    flags =
      for key <- [:main, :init, :step, :backend, :max_steps],
          Keyword.has_key?(opts, key),
          do: "--#{String.replace(to_string(key), "_", "-")}=#{opts[key]}"

    isolation ++
      ["--#{type}=#{label}"] ++ flags ++ Enum.flat_map(Keyword.get(opts, :quint, []), &extra/1)
  end

  defp extra({key, true}), do: ["--#{key}"]

  defp extra({key, values}) when is_list(values),
    do: ["--#{key}" | Enum.map(values, &to_string/1)]

  defp extra({key, v}), do: ["--#{key}=#{v}"]

  defp describe({type, label}, opts) do
    backend = if opts[:backend], do: to_string(opts[:backend]), else: :unknown
    depth = Keyword.get(opts, :max_steps, :unknown)
    extras = Keyword.get(opts, :quint, [])

    constraints =
      for {"state-constraints", values} <- extras, v <- List.wrap(values), name?(v), do: v

    {method, scope} = scope(backend, extras)

    %{
      query: %{type: type, label: label},
      main: opts[:main] || :unknown,
      init: opts[:init] || "init",
      step: opts[:step] || "step",
      backend: backend,
      requested_backend: if(opts[:backend], do: backend, else: :quint_default),
      requested_max_steps: depth,
      max_steps: if(scope == :bounded, do: depth, else: :unknown),
      method: method,
      scope: scope,
      constraints: constraints,
      limitations: [:model_only]
    }
  end

  defp scope(backend, extras) do
    cond do
      not Enum.all?(extras, fn {name, _} -> name in ["state-constraints", "verbosity"] end) ->
        {:unknown, :unknown}

      backend == "apalache" ->
        {:bounded_model_checking, :bounded}

      backend in ["veil", "tlc"] ->
        {:explicit_state, :finite_instance}

      true ->
        {:unknown, :unknown}
    end
  end

  # Quint 0.35 also reports Apalache deadlocks as violations, even with a named invariant.
  defp decode(_, 1, %{
         "stage" => "verifying",
         "status" => "violation",
         "message" => "reached a deadlock"
       }),
       do: %{status: :error, stage: :verification, reason: :deadlock}

  defp decode(_, 1, %{
         "stage" => "verifying",
         "status" => "failure",
         "errors" => [],
         "message" => message
       })
       when is_binary(message) and message != "" do
    %{
      status: :error,
      stage: :verification,
      reason: :verifier_failure,
      diagnostic: String.byte_slice(message, 0, 2048) |> :binary.copy()
    }
  end

  defp decode(q, code, %{"stage" => "verifying", "status" => status, "errors" => []} = s) do
    case verdict(q, code, status, s) do
      :error -> ambiguous()
      :inconclusive -> %{status: :inconclusive, stage: :verification, reason: :incomplete}
      result -> %{status: result}
    end
  end

  defp decode(_, 1, %{"stage" => step, "errors" => [_ | _]})
       when step in ["parsing", "typechecking", "resolving"],
       do: %{status: :invalid_model, stage: :model, reason: :invalid_model}

  defp decode(_, _, _), do: ambiguous()
  defp ambiguous, do: %{status: :error, stage: :verification, reason: :unexpected_result}

  # Quint 0.35 adds a summary even for ordinary negative results. Never infer
  # a verdict from it, but reject diagnostics inconsistent with the status.
  defp verdict(_, _, _, %{"messages" => messages}) when messages != [], do: :error
  defp verdict(_, 0, _, %{"message" => _}), do: :error

  defp verdict(_, 1, "violation", %{"message" => message})
       when message != "found a counterexample", do: :error

  defp verdict(_, 1, "not observed", %{"message" => message})
       when message != "Observation not reached", do: :error

  defp verdict({:observation, _}, _, _, %{"violated" => v}) when v != [], do: :error

  defp verdict({type, _}, _, _, %{"reached" => r}) when type != :observation and r != [],
    do: :error

  defp verdict(_, 1, status, _) when status in ["interrupted", "incomplete"], do: :inconclusive
  defp verdict({:observation, label}, 0, "observed", %{"reached" => [label]}), do: :reached

  defp verdict({:observation, _}, 1, "not observed", s) do
    if Map.get(s, "reached", []) == [], do: :not_reached, else: :error
  end

  defp verdict({:observation, _}, _, _, _), do: :error

  defp verdict({_, label}, code, status, s) do
    case {code, status, Map.get(s, "violated", []), Map.get(s, "invariants", [])} do
      {0, "ok", [], names} when names in [[], [label]] ->
        :checked

      {1, "violation", bad, names} when bad in [[], [label]] and names in [[], [label]] ->
        :counterexample

      _ ->
        :error
    end
  end
end
