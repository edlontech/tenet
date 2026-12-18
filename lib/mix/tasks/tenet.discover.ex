defmodule Mix.Tasks.Tenet.Discover do
  use Mix.Task
  @shortdoc "Discovers hypotheses on a configured Tenet target"
  @moduledoc """
  Runs `mix tenet.discover NAME [--format json]` with a compiled module
  configured in `:tenet_targets`. Its `discover/0` returns `{source, options}`.
  """
  alias Tenet.Discovery.CLI
  @impl Mix.Task
  def run(args), do: CLI.run(:discovery, args)
end
