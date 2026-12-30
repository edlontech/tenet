defmodule Tenet.ModelChecking.CLI do
  @moduledoc false
  alias Tenet.ModelChecking.Report

  @flags [
    format: :string,
    invariant: :string,
    temporal: :string,
    observation: :string,
    main: :string,
    init: :string,
    step: :string,
    backend: :string,
    max_steps: :integer,
    save_to: :string
  ]

  @doc "Runs a Mix task. Exits with the code from `execute/2` unless it is 0."
  @spec run(:verification | :witness, [String.t()]) :: :ok
  def run(kind, args) do
    # The checker runs under erlexec. The host application is not needed, and a
    # failed start surfaces as a transport error in the report.
    Application.ensure_all_started(:tenet)

    case execute(kind, args) do
      0 -> :ok
      code -> exit({:shutdown, code})
    end
  end

  @doc """
  Runs one model query, prints one report as JSON or text and returns the exit code.

  0 for checked or reached, 1 for a counterexample or a target not reached, 2 for anything else.
  """
  @spec execute(:verification | :witness, [String.t()]) :: 0 | 1 | 2
  def execute(kind, args) do
    {opts, paths, invalid} = OptionParser.parse(args, strict: @flags)
    {format, opts} = Keyword.pop(opts, :format, "text")

    report =
      if invalid == [] and format in ["json", "text"] and match?([_], paths),
        do: search(kind, hd(paths), opts),
        else: Report.model(%{kind: kind, stage: :options, reason: :invalid_options}, nil)

    public = Report.public(report)

    if format == "json" do
      IO.puts(JSON.encode!(public))
    else
      IO.puts("#{kind}: #{report.status}")
      IO.puts(inspect(public, pretty: true, limit: :infinity))
    end

    exit_code(report)
  end

  defp search(:verification, model, opts), do: Tenet.verify(model, opts)
  defp search(:witness, model, opts), do: Tenet.witness(model, opts)

  defp exit_code(%{status: status}) when status in [:checked, :reached], do: 0
  defp exit_code(%{status: status}) when status in [:counterexample, :not_reached], do: 1
  defp exit_code(_), do: 2
end
