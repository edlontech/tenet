defmodule Tenet.LifecycleTarget do
  @moduledoc false
  def discover do
    {[[:attach, :drain, :detach], [:attach, :drain_failed, :detach]], [families: [:precedence]]}
  end

  def challenge do
    {"test/fixtures/lifecycle.qnt", [[:attach, :drain, :detach, :replay]], [complete: true]}
  end
end

defmodule Tenet.BrokenTarget do
  @moduledoc false
  def discover do
    IO.puts("SECRET")
    raise "SECRET"
  end

  def challenge, do: :malformed
end
