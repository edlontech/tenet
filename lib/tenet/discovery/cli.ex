defmodule Tenet.Discovery.CLI do
  @moduledoc false
  alias Tenet.Discovery.Report

  def run(kind, args) do
    case execute(kind, args) do
      0 -> :ok
      code -> exit({:shutdown, code})
    end
  end

  def execute(kind, args) do
    report = invoke(kind, args)

    if Enum.chunk_every(args, 2, 1, :discard) |> Enum.member?(["--format", "json"]) do
      IO.puts(JSON.encode!(Report.public(report)))
    else
      IO.puts("#{kind}: #{report.status}")
      IO.puts(inspect(Report.public(report), pretty: true, limit: :infinity))
    end

    exit_code(report)
  end

  def exit_code(%{status: status}) when status in [:completed, :supported], do: 0
  def exit_code(%{status: status}) when status in [:contradicted, :violation], do: 1
  def exit_code(_), do: 2

  defp invoke(kind, args) do
    name = target_name(args)
    targets = Mix.Project.config()[:tenet_targets] || %{}
    module = Map.fetch!(targets, name)

    "" |> StringIO.open(&quiet_call(kind, module, &1)) |> elem(1)
  catch
    _, _ -> Report.error(kind, :target, :invalid_target)
  end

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

  defp target_name([name]), do: name
  defp target_name([name, "--format", format]) when format in ["json", "text"], do: name

  defp call(:discovery, module) do
    {source, opts} = module.discover()
    Tenet.discover(source, opts)
  end

  defp call(:challenge, module) do
    {subject, traces, opts} = module.challenge()
    Tenet.challenge(subject, traces, opts)
  end
end
