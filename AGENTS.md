# Tenet

Tenet is an Elixir library, published on Hex, for checking event sequences in ExUnit with contracts, replay and optional Quint models. Start with `README.md` and `guides/` for what it does.

## Layout

- `lib/tenet.ex`, `lib/tenet/`: the library. The public API is the "Public API" group in `mix.exs` `docs/0`; treat the rest as internal.
- `lib/mix/tasks/`: `tenet.discover`, `tenet.challenge`, `tenet.verify`, `tenet.witness`.
- `quint/`: Quint side library, shipped in the Hex package. `*_test.qnt` files are excluded from the package.
- `test/support/`: fixtures compiled in `:test`, including the targets named by `:tenet_targets` in `mix.exs`. `test/fixtures/`: `.qnt` models.
- `guides/`: ExDoc guides. `usage-rules.md` and `usage-rules/skills/`: instructions shipped to agents in projects that depend on Tenet.
- `examples/`: local experiments, excluded through `.git/info/exclude`. Never commit them and never depend on them from `lib/` or `test/`.

## Toolchain

`mise.toml` pins Elixir and Erlang. `mise.ci.toml` adds Node and the Quint version CI uses. Quint tests also need the Rust evaluator and `quint veil install`.

Tenet reaches Quint only through the one-shot CLI in `Tenet.Quint.CLI`, run under `:erlexec`. Do not add a persistent evaluator or another transport.

## Gates

CI (`.github/workflows/ci.yaml`) runs these, in this order. Run them before calling a change done:

```sh
mix compile --warnings-as-errors --force
mix format --check-formatted
mix credo --strict
mix dialyzer
mix test                 # native suite; :quint is excluded by default
mix test --only quint    # needs Quint
```

Run `mix test --only quint` only when the change touches Quint, discovery, model checking or the Mix tasks. It also runs every `quint/**/*_test.qnt` through `test/tenet/quint/library_test.exs`.

## Tests

- Tag every test that needs the `quint` executable with `@tag :quint`. The native suite must pass without Quint installed.
- Do not write tests that spawn a child `elixir` VM to run a script.
- Do not test a dependency's own behaviour, only Tenet's use of it.
- Tests write scratch files under `tmp/` (ignored) through ExUnit's `:tmp_dir`.

## Code

- Every public function has `@doc` and `@spec`, in internal modules too. Internal modules use `@moduledoc false`, which keeps them out of the published docs.
- Dialyzer needs `plt_add_apps: [:ex_unit, :mix]` because Tenet calls ExUnit at runtime. Do not add `:ex_unit` to `extra_applications`.
- For Sobelow file warnings on trusted local paths, add a reviewed `# sobelow_skip [...]` on the function. No project-wide ignores.

## Docs

- Keep `README.md` short: the pitch, installation, one quick start and links. Details go in a guide.
- A new guide must be added to the `guides` list in `mix.exs` `docs/0` and linked from the README.
- Installation instructions assume the Hex package, not a path dependency.
- When the public API or a Mix task changes, update the matching guide, `usage-rules.md` and `usage-rules/skills/tenet-verification/SKILL.md` in the same change.

## Version control and releases

- Commit messages are one line in Conventional Commits form (`feat:`, `fix:`, `docs:`, ...). release-please reads them to pick the next version and write the changelog.
- Do not edit the version in `mix.exs` or in the README's `x-release-please` block by hand. Merging the release PR on `main` publishes to Hex.
