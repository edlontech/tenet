defmodule Tenet.Discovery.BoundaryTest do
  use ExUnit.Case, async: true
  alias Tenet.Discovery.Pager
  alias Tenet.Discovery.Projection
  alias Tenet.Quint.Discovery, as: Codec

  test "wide evidence stays compact before catalog preflight" do
    tags = ~w(a b c d e f g h i j k l m n o p q r s t u v w x y z)a
    corpus = List.duplicate(List.duplicate(tags, 30) |> List.flatten(), 5)
    {:ok, {e, _}} = Projection.traces(corpus, [])
    assert :erlang.external_size(e.groups) < 100_000
    assert Projection.rows(hd(e.groups), e.schema) == :too_large

    short = Enum.take(hd(corpus), 300)
    {:ok, {dense, _}} = Projection.traces([short], [])
    {:ok, {compact, _}} = Projection.traces(List.duplicate(short, 5), [])
    assert Projection.rows(hd(compact.groups), compact.schema) == hd(dense.groups).rows
  end

  @tag :quint
  test "wide catalog replies split independently of dense histories" do
    tags = ~w(a b c d e f g h i j k l)a
    wide = Tenet.discover([tags], families: [:precedence])
    assert length(wide.supported) == 66

    # Use wide snapshots to force a byte split without a long simulation.
    fields = ~w(a b c d e f g h i j k l m n o p q r s t u v w x y z)a
    history = List.duplicate(:a, 45)

    opts = [
      initial: Map.new(fields, &{&1, 9_007_199_254_000_000}),
      project: fn _, s -> %{s | a: s.a + 1} end
    ]

    {:ok, {dense, _}} = Projection.traces(List.duplicate(history, 4), opts)

    assert {:ok, [%{status: :supported, counts: %{supported: 4}}]} =
             Pager.check(dense, [%{row: [1, 5, 0, 1, 1, 1]}])
  end

  test "a suppressed status cannot silently remove a selected candidate" do
    ctx = %{op: 4, n: 1, ids: [7], batch: 9, frozen: true}
    reply = JSON.encode!(Codec.frame([[7, 0]], ctx))
    assert {:error, {:decode, :invalid_frame}} = Codec.decode(reply, ctx)
  end

  @tag :quint
  test "a later oversized page cannot erase an earlier challenge witness" do
    max = 9_007_199_254_740_991

    r =
      Tenet.discover([[:up]],
        families: [:monotonicity],
        initial: %{x: 0, a: max, b: max, c: max, d: max},
        project: fn tag, s -> %{s | x: if(tag == :up, do: 1, else: -1)} end
      )

    assert [%{key: key}] = r.supported
    result = Tenet.challenge(r, [[:down], List.duplicate(:up, 1000)])

    assert %{
             status: :error,
             incomplete: true,
             reason: :too_large,
             findings: [%{key: ^key, witness: %{trace: 1, event: 1}}]
           } = result
  end
end
