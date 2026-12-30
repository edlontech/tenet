defmodule Tenet.Contract do
  @moduledoc """
  Defines a native contract over a chronological list of events.

  Implement `initial_state/0` and `transition/2` as deterministic functions.
  Their return values are the state, including `nil` and tagged tuples.
  Declare checks in the order they should run within each phase:

      defmodule QueueContract do
        use Tenet.Contract

        def initial_state, do: []
        def transition({:queued, id}, pending), do: pending ++ [id]
        def transition({:removed, id}, pending), do: List.delete(pending, id)

        precondition "only pending prompts can be removed", {:removed, id}, pending do
          assert id in pending
        end

        invariant "at most eight pending prompts", pending do
          length(pending) <= 8
        end

        completion "queue drained", pending do
          pending == []
        end
      end

  Each name must be a unique, nonempty string literal. Checks fail on a raised
  ExUnit assertion, `false` or `nil`. Returning `:error` or an `:error` tuple is
  a contract error, so it cannot pass by accident. Any other normal return passes.
  """

  @callback initial_state() :: term()
  @callback transition(event :: term(), state :: term()) :: term()

  defmacro __using__(_opts) do
    Module.register_attribute(__CALLER__.module, :tenet_checks, accumulate: true)

    quote do
      @behaviour Tenet.Contract
      import ExUnit.Assertions
      import Tenet.Contract, only: [precondition: 4, invariant: 3, completion: 3]
      @before_compile Tenet.Contract

      @doc false
      @spec __tenet_checks__() :: [
              {:precondition | :invariant | :completion, String.t(), Path.t(), non_neg_integer(),
               (term(), term() -> :skip | {:checked, term()})}
            ]
      def __tenet_checks__
    end
  end

  @doc "Checks the old state before a matching event's transition."
  defmacro precondition(name, event, state, do: body) do
    check =
      quote generated: true do
        fn value, unquote(state) ->
          case value do
            unquote(event) -> {:checked, unquote(body)}
            _ -> :skip
          end
        end
      end

    register(:precondition, name, check, __CALLER__)
  end

  @doc "Checks the initial state and each resulting state."
  defmacro invariant(name, state, do: body) do
    register(:invariant, name, state_check(state, body), __CALLER__)
  end

  @doc "Checks the final state only when completion is requested."
  defmacro completion(name, state, do: body) do
    register(:completion, name, state_check(state, body), __CALLER__)
  end

  defp state_check(state, body) do
    quote do
      fn _, unquote(state) -> {:checked, unquote(body)} end
    end
  end

  defp register(phase, name, check, caller) do
    unless is_binary(name) and name != "" do
      raise CompileError,
        file: caller.file,
        line: caller.line,
        description: "property name must be a nonempty string literal"
    end

    checks = Module.get_attribute(caller.module, :tenet_checks)

    if List.keymember?(checks, name, 1) do
      raise CompileError,
        file: caller.file,
        line: caller.line,
        description: "duplicate property name: #{inspect(name)}"
    end

    entry = {phase, name, caller.file, caller.line, {:__tenet_check__, [], [name]}}
    Module.put_attribute(caller.module, :tenet_checks, entry)

    quote do
      defp __tenet_check__(unquote(name)), do: unquote(check)
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    checks =
      env.module
      |> Module.get_attribute(:tenet_checks)
      |> Enum.reverse()
      |> Enum.map(fn entry -> {:{}, [], Tuple.to_list(entry)} end)

    quote do
      def __tenet_checks__, do: unquote(checks)
    end
  end
end
