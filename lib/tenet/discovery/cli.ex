defmodule Tenet.Discovery.CLI do
  @moduledoc false
  alias Tenet.Discovery.Report

  @doc "Runs a Mix task. Exits with the code from `execute/2` unless it is 0."
  @spec run(:discovery | :challenge, [String.t()]) :: :ok
  def run(kind, args) do
    case execute(kind, args) do
      0 -> :ok
      code -> exit({:shutdown, code})
    end
  end

  @doc "Calls the named target, prints one report as JSON or text and returns the exit code."
  @spec execute(:discovery | :challenge, [String.t()]) :: 0 | 1 | 2
  def execute(kind, args) do
    {opts, names, invalid} = OptionParser.parse(args, strict: [format: :string])
    format = Keyword.get(opts, :format, "text")

    report =
      if invalid == [] and format in ["json", "text"],
        do: invoke(kind, names),
        else: Report.error(kind, :options, :invalid_options)

    if format == "json" do
      IO.puts(JSON.encode!(Report.public(report)))
    else
      IO.puts("#{kind}: #{report.status}")
      IO.puts(inspect(Report.public(report), pretty: true, limit: :infinity))
    end

    exit_code(report)
  end

  @doc "0 for completed or supported, 1 for contradicted or violation, 2 for anything else."
  @spec exit_code(map()) :: 0 | 1 | 2
  def exit_code(%{status: status}) when status in [:completed, :supported], do: 0
  def exit_code(%{status: status}) when status in [:contradicted, :violation], do: 1
  def exit_code(_), do: 2

  defp invoke(kind, [name]) do
    case Mix.Project.config()[:tenet_targets] do
      %{^name => module} -> "" |> StringIO.open(&quiet_call(kind, module, &1)) |> elem(1)
      _ -> Report.error(kind, :target, :unknown_target)
    end
  catch
    _, _ -> Report.error(kind, :target, :invalid_target)
  end

  defp invoke(kind, _), do: Report.error(kind, :options, :invalid_options)

  defp quiet_call(kind, module, device) do
    leader = Process.group_leader()
    Process.group_leader(self(), device)

    try do
      Mix.Task.run("app.start")
      call(kind, module)
    after
      Process.group_leader(self(), leader)
    end
  end

  defp call(:discovery, module) do
    {source, opts} = module.discover()
    Tenet.discover(source, opts)
  end

  defp call(:challenge, module) do
    {subject, traces, opts} = module.challenge()
    Tenet.challenge(subject, traces, opts)
  end
end
