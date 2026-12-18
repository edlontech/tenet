defmodule Mix.Tasks.Tenet.Challenge do
  use Mix.Task
  @shortdoc "Checks fresh histories on a configured Tenet target"
  @moduledoc """
  Runs `mix tenet.challenge NAME [--format json]` with a compiled module
  configured in `:tenet_targets`. Its `challenge/0` returns `{subject, corpus, options}`.
  """
  alias Tenet.Discovery.CLI
  @impl Mix.Task
  def run(args), do: CLI.run(:challenge, args)
end
