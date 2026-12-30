defmodule Mix.Tasks.Tenet.Verify do
  use Mix.Task
  @shortdoc "Checks one invariant or temporal property of a Quint model"
  @moduledoc """
  Runs `mix tenet.verify MODEL --invariant NAME [--format json]` through
  `Tenet.verify/2`. Use `--temporal NAME` for a temporal property. Also takes
  `--main`, `--init`, `--step`, `--backend`, `--max-steps` and `--save-to`.
  Exits 0 when checked, 1 on a counterexample and 2 otherwise.
  """
  alias Tenet.ModelChecking.CLI
  @impl Mix.Task
  def run(args), do: CLI.run(:verification, args)
end
