defmodule Mix.Tasks.Tenet.Witness do
  use Mix.Task
  @shortdoc "Searches a Quint model for one named observation"
  @moduledoc """
  Runs `mix tenet.witness MODEL --observation NAME [--format json]` through
  `Tenet.witness/2`. Also takes `--main`, `--init`, `--step`, `--backend`,
  `--max-steps` and `--save-to`. Exits 0 when reached, 1 when a completed
  search did not reach it and 2 otherwise.
  """
  alias Tenet.ModelChecking.CLI
  @impl Mix.Task
  def run(args), do: CLI.run(:witness, args)
end
