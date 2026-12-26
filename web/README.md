# cascode_web

Pages for a `Cascode.Session`: the chat, a table of its decisions, and each run as a tree of steps, all updated as
things happen; and for environments (`Cascode.Environment`) a list of them, a page on each, and one to design it. It also has a small JSON API for scripts. It is a library; nothing starts unless you start it. It needs no
Node and no build step.

When the session has a picture of now (`now:` among its options, `Cascode.Now`), a line above the chat lists what is active,
as each message lights it and as it fades.

## Mounting in a Phoenix app

Add the dependency (it brings `cascode` along):

```elixir
{:cascode_web, git: "https://github.com/OpenReplicant/Cascode", branch: "main", subdir: "web"}
```

Take it with `subdir:`, not `sparse:`: the package needs the library at the repository's root. Then make sure your endpoint has `socket "/live", Phoenix.LiveView.Socket`, and in your
router, inside a scope that already checks who is looking:

```elixir
import CascodeWeb.Router

scope "/" do
  pipe_through [:browser, :require_user]
  cascode_session "/assistant", session: MySession, title: "Helper"
end
```

This gives `/assistant` (the chat), `/assistant/decisions`, `/assistant/runs/:run` and `/assistant/assets`. `:session` is
the session's name, written out in the router (an atom or `{:via, Registry, {Reg, name}}`). The session may start later or
be restarted; the pages say "not answering" and look again every 2 s. Other options: `:socket` (default `"/live"`) and
`:on_mount`. The pages use no inline script or style, so a strict content security policy fits.

## Environments

```elixir
cascode_environments "/environments", environments: ["assistant", "watch"]
```

in the same way gives the list of the environments at `/environments`, and for each `/environments/NAME` (its events as they come,
a form to try one, what it senses and does, its settings), `/environments/NAME/design` (the whole cascade, to change), `/environments/NAME/chat` when a person is in it,
`/environments/NAME/decisions` and `/environments/NAME/runs/:run`. A name stands for the session that `Cascode.Environment` starts;
write `{name, session}` for one that has another. Whoever may open these pages may send events, say yes to an action and change the settings.
Run alone (`CascodeWeb`), the option `today: [{"Graph", fn -> {:ok, [%{text: "...", url: "..."}]} end}]` makes this list the page Today: first what waits for
your yes, in the environments and in those lists, what went wrong in the last day, and what each environment last said by itself.
[docs/environments.md](../docs/environments.md) says how an environment is described.

## A map in your own page

`CascodeWeb.Map` draws parts in groups with the links between them, in a LiveView page with `hooks.js`. A page without LiveView loads
`g6/g6-5.1.1.min.js` and `map.js` from `CascodeWeb.Assets` and calls `cascodeMap(element, data, {pick})`. The data is the same; the module says what it is.

## Inside another page

The chat can be a panel in a LiveView page of another program, beside what it is about:

```elixir
live_render(@socket, CascodeWeb.ChatLive, id: "chat", session: CascodeWeb.beside(MySession, base: "http://127.0.0.1:8110"))
```

That page decides who sees it: whoever does can read the conversation and speak in it. It serves `CascodeWeb.Assets` at a path of its own and
loads two files from there: `app.css`, which changes nothing outside the chat, and `hooks.js`, before its own script, which puts the chat's hooks in
`window.liveHooks` for its `LiveSocket`. In there the chat has no heading of its own, fits a width of 280 pixels, and takes the colours that the page sets,
by the names of the MCP Apps standard (`--color-background-primary` and so on) and `--color-active`, for what is active. `:base` is where the
decisions and runs are; they open in a window of their own, and without it there are no links to them. The ids `turns`, `say`, `settings`, `interrupting`, `model`, `now` and `stop` are
its own. Draw it once the page is connected: then one that cannot start does not take the page with it.

## Running alone

[`examples/page.exs`](examples/page.exs) is a script that does this. In a script, end with `Process.sleep(:infinity)`: with
`mix run --no-halt` the script's process ends and takes its supervisor with it.

```elixir
# in your supervision tree, or on its own
children = [
  {Cascode.Session, name: MySession, loop: [ledger_path: "ledger.jsonl", tiers: [{Cascode.Tier.System2, opts}]]},
  {CascodeWeb,
   session: MySession,
   password: fn -> System.fetch_env!("PAGE_PASSWORD") end,
   port: 8110,
   bind: {127, 0, 0, 1}}
]

Supervisor.start_link(children, strategy: :one_for_one)
```

With `environments: ["assistant", "watch"]` in place of `:session`, or beside it, the pages of those are at `/environments`; without a
`:session` that is the first page. `/health` is then 200 while all of them are alive.

`:password` is at least 12 bytes, or a function that returns it (called when it starts, so no child specification or crash
report holds it). Any name signs in with it, by HTTP Basic. `GET /health` needs no sign-in: 200 while the session is
alive, else 503. Only one runs per node. It sets Phoenix's JSON library and parameter filter when the host has not.

## JSON API

Same sign-in; POST needs `content-type: application/json` (415 otherwise).

```
POST /api/say {"text": "hi", "wait": true}   the turn, once it has ended; without wait, {"id"}
POST /api/event {"event": {"type": "alert", "source": "monitor"}, "replace": false, "wait": true}   the same, for an event
GET  /api/settings     POST /api/settings {"messages": "each"}   how it cuts in, and which "model" answers
POST /api/interrupt {}     POST /api/new {}
POST /api/rate {"id": 1, "good": true, "note": "ok"}     POST /api/answer {"id": 1, "yes": true}
POST /api/outcome {"event": "a-1", "source": "monitor", "outcome": {"source": "env", "result": "good"}}   (or {"decision": 7, ...})
GET  /api/view     GET /api/stats
POST /api/preview {"event": {...}}   what would be decided, and done, without doing it
POST /api/reset {"names": ["rules"]}   takes settings back; without names all of them
```

For an environment each of these is under `/api/environments/NAME`, such as `/api/environments/watch/event`. Only an event of a source
from `post` is taken there; one that does not fit is 400 with the reason, and one of a source that is off is 409.

An outcome's source `person` is a person's word, as `rate` is; `session` is the session's own and refused here.

Bad input is 400, an unknown number 404, a source past its limit 429, a session that is not there 503; each has `{"message"}`.

## Tests

After `mix deps.get`, `mix test` runs offline against a real session.
