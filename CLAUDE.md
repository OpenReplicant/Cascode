# Cascode

Name decided by the user on 2026-12-08: **Cascode** (a cascode is a two-stage amplifier, a fast stage feeding
a stable one; also cascade + code). The folder keeps its old name.

Cascode is the cascading agent loop, an Elixir library (`lib/`, `test/`, `mix.exs`; `mix test`, offline, no
dependencies), under the OpenReplicant re-plan (Substrate `docs/replan-2026-12-18.md`; where the build stands:
Substrate `docs/replan-handoff.md`). Pete, 2026-12-19: "cascode is the cascading agent loop"; supervision, placement and
proxies are Morphogen's. `README.md` says what the library does. `web/` is a second package, `cascode_web`: the pages on a
`Cascode.Session` (Phoenix LiveView). It calls only the session's functions, and the loop never needs Phoenix.

The earlier Python version is not in this tree: it is at the tag `archive/python-1` (`archive/python-2` adds the replay
recorders). Do not quote its defaults, commands or test counts as current. `s1-specs/` is its design and mostly describes
it; `s1-specs/skill-standard.md` is current. `results/` and `REPRODUCE.md` are its results. The Python-era notes this file
used to hold are in `docs/earlier/claude-md-history-2026-12-19.md`, and the older ones in `docs/earlier/claude-md-history-2026-12-10.md`.

## Rules

- Tests are offline: `mix test`, here and in `web/`; CI (`.github/workflows/elixir.yml`) also runs `mix format --check-formatted` and
  `MIX_ENV=test mix compile --warnings-as-errors`.
- Reward, `goal_met`, labels and eval expectations never reach a decision state, packet or prompt.
- Generate and judge are separate procedures (the user, 2026-12-06). This loop, any agent, a specialist or an optimizer
  proposes; only the judge (Morphogen) grades; nothing here may grade its own output.
- Items tagged [P] or [U] in the specs are proposals or unverified: flag what turns out wrong in the spec's Changes
  section instead of working around it silently.
- Verify at the source (the API, the code, vendor docs) before saying something is unavailable or unsupported.
- Never print the values in `.env` (only key names). Commit when asked. Changes go by pull request, one for
  a milestone; Claude may merge its own once the tests pass (the user, 2026-12-20).
- MIT licensed (the user, 2026-12-07).
