# Changelog

## Unreleased

- **Which questions to ask now** (`Cascode.Questions`): patterns over features, as data and filed by feature, wake questions; each runs in its own process, answers wake others, and what shares a
  slow model is chosen by what it is worth for its time within an event's budget. **Situations** (`Cascode.Situations`) add the answers up: several at once with how likely each is, fading,
  corrected with a word, and only ever making an agent more careful.
- **System 2 can be steered while it works**: held and let go on (`hold/1`, `go_on/1`), given one more message (`add/2`), and stopped with how much of its reply was heard
  (`interrupt/2`); the next message then goes with what was not. A run that was stopped keeps its messages in the ledger. Cascode's loop asks a silent model once for its words, and
  stops a call that keeps returning the same. The message `{:cascode, :interrupt}` is now `{:cascode, :interrupt, heard}`, and a backend in Elixir is given `added`.
- **Goose as a backend, and as the default harness** (`Cascode.System2.Goose`, `backend: {:acp, opts}`), with Claude Code for Anthropic's own models.
- **Draft, not built**: a skill that says what should come of it, with several ways to get there (`cascade-skills/standard.md`, "Next: outcomes").
- **A board** (`Cascode.Board`): a graph in memory that events and actors write, with rules as data over several things and their links, which tell a session
  whatever came last. A rule may want that something is so for a time (`for_ms`), which is how a program says what it expects; attention goes along the links and fades
  (`attention`); and the events of a rule keep the `traceparent` of what caused them. **A loop that is inspected shows no keys**: a report of a crash could have held those of its tiers.
- **A sense** (`Cascode.Sense`): tells one thing apart, by the cheapest level that can, and writes it on a board with how sure it is and what told it, where a rule can want it. It is
  corrected with a word (`correct/3`, and `Cascode.Session.teach/4` for any session), which holds from then on for the same text; `record/1` says how each level did. A
  board's `:to` takes a filter for each, `Cascode.Tier.ExactCache` an `:of`, and there is a hook `PostTeach`.
- **Fixed: an error about options quoted all of them**, keys too, in what it raised and so in a log. Now only the option that is wrong is named.
- **A board that is kept** (`Cascode.Board.Keep`): written to a Graphboard while it runs and loaded after a restart, expectations with the time they began. `own: true` on
  `Cascode.Source.Graph` marks what was written with its own key.
- **Traces** (`Cascode.Trace`, OpenTelemetry over HTTP as JSON, no dependency): how long each level, run, model call and tool took, without content, in one trace with the event
  that caused it and the model's gateway. Off unless given.
- **The skill standard is called Cascade Skills**, its folder in a skill `cascade/` (it was `system1/`), and its text is in [cascade-skills/](cascade-skills/README.md). A
  skill with the old folder has to be renamed: the old one is not read. **Drafts, not built**: signals of what came of a decision, and environments that go in rounds.
- **A skill as a small job beside a conversation** (`cascade/job.json`, `Cascode.Job`), in a context of its own on one of a llama.cpp server's slots (`Cascode.Slot`), where it
  gives way while the conversation needs the model. **A JSON answer read while it is written** (`Cascode.Card`).
- **The skill standard v0.2** ([cascade-skills/standard.md](cascade-skills/standard.md)). An operator is now a decision and a filler an implementation: `Cascode.Decision`,
  `cascade/decisions.json` with `allowedAnswers` and `right_when`, the option `:implementations` (it was `:operators`), and `name` in the ledger's records of what was asked,
  checked and stopped. A skill of v0.1 has to be changed and pinned again; stops and checks in an older ledger are not read.
- **A level that your program gives** (`{"level": "decider", "decider": NAME}` and `:deciders`, `Cascode.Tier.Decider`): a function that answers or abstains, such as a small
  model trained for this one decision, or something that keeps up with a fast world by itself.
- **What comes next in the standard is written down** (sensors that go from a large model to a rule, and trees whose numbers and branches are learned in use): not built.
- **A skill as a flow of steps** (`cascade/process.json`, `Cascode.Process`): tools, decisions, texts by a model, a person's yes, limits and what follows an error. It does not load
  with a way round that has no limit, or a step that cannot be undone without a person's yes before it. A program runs it; no level of the loop does yet.
- **A limit on thinking by the kind of step** (`:think_tokens`, `:think_models`, `Cascode.System2.Think`; the same keys in an environment's file, and the first
  is a setting too). It leaves the prompt as it was, so a model server reads nothing again. Off unless set, and sent only to the models that are said to take it.
- **The page Today** (`CascodeWeb`, `today:`): what waits for a person's yes, here and in the lists of other programs, what went wrong, and what each environment said by itself.
- **What was said is in memory after two seconds** (`Cascode.System2.Keep`, `:idle`; it was five minutes), and what comes from memory with a message leaves out what the
  conversation still has. For that `Cascode.System2.Graphboard.remind/1` gives a function of two arguments; `:remind` takes one of one argument as before.
- **Text from strangers** (`Cascode.System2.Guard`, [docs/guide.md](docs/guide.md#text-from-strangers)): a tool, a folder, a memory, a helper or a source
  is marked with `untrusted`. Once such text is in a conversation, what acts waits for a person's yes, answers hold no picture and no address of the model's own
  making, and an answer is not remembered by itself. On by default (`guard`), and without effect until something is marked. New on a tool: `acts`.
- **The choice of models has only those that can talk**, with those that are free by themselves. `Session.models/1` also says which only decide.
- **Environments** (`Cascode.Environment`, [docs/environments.md](docs/environments.md)): what a loop senses, does and forgets
  and which levels answer, described in one JSON file and checked at the start. Several run in one program.
- **The agent in the environment's file** (`Cascode.Environment.Agent`): the level `model` takes a prompt or its file, thinking, tools, files,
  memory on a Graphboard, tools of MCP servers, helpers, recipes and what waits for a yes. How it goes about its work is a setting that
  changes while it runs.
- **A map of an environment** on its page: pick a part to see what it is and to set it; events light up what they go through.
  `CascodeWeb.Map` draws any parts and links, and `map.js` works without LiveView. It brings G6 5.1.1 (MIT), fetched only by a page with a map.
  A link may have a `label`, written along it, and a `title`, shown by the pointer.
- **A page to design an environment** (`Cascode.Environment.Design`, `NAME/design`): the whole cascade as a map, every rule and every step of a skill, with how
  many events went there. Parts are changed by hand or by a model that has the design before it (`Cascode.Environment.Designer`); a draft is tried on the last events
  and saved to the files by a person, with `design: true`. `Cascode.Patch` is JSON Patch (RFC 6902), `Cascode.Session.past/2` the last decisions.
- **An environment that is only a conversation** can be run as one `Cascode.Session` by a program that watches its sessions itself (`Cascode.Environment.conversation/1`).
  The pages then begin with its chat, which leads to its design.
- **Off the record**: a conversation beside the one that is kept, on the page or with `Cascode.Session.off_record/1`. Its ledger is in memory
  (`Cascode.Ledger.open(:memory)`), no hook hears of it, only local models answer, and it is gone with the page.
- **The model is chosen on the page**, from those that the gateway lists (`Cascode.Session.models/1`, the setting `"model"`). One outside this machine
  answers only in a conversation marked as project work.
- **What day it is** goes with each message to the agent of an environment (`today`); with `Cascode.Tier.System2` it is `today: true`. Before, no model was told.
- Where the model must name an action, the line with which it does so is no longer shown as part of its answer.
- **An example that is a project manager** (`web/examples/environments/project-manager.json`), on a Graphboard.
- **A timer at a time of the day** (`at`, `days`), such as each morning.
- **Two sources**: `Cascode.Source.Web` looks at an address now and then, `Cascode.Source.Files` follows a file or a folder.
- **Actions**: a decision can call an address or a tool named in the description, at most once, after a person's yes when it says so;
  what it did is an event in the ledger (`Cascode.Environment.Actions`).
- `Cascode.Session`: an event that is too old is dropped, fields are left out or replaced by a digest before anything is written,
  `preview/2` says what would be decided without doing it, `stats/1` counts, `reset/2` takes settings back. A turn also has
  `at`, `action`, `tried` and `did`.
- **Pages**: the list of environments, one environment with its events, a form to try one and its settings; the JSON API for each
  environment under `/api/environments/NAME`. A page or an API of one session is as it was.
- The page example starts two environments; its first page is their list.
- **Claude through your own Claude Code** (`Cascode.ClaudeServer`, [docs/claude-server.md](docs/claude-server.md)): a small server with OpenAI's
  chat API that starts `claude -p` for each request, for one person's own programs and own subscription. It is off unless you start it.
- `Cascode.HTTP` also speaks `https://`, for the sources and actions; the library now needs Erlang's `ssl`.

## 0.1.0

The first tagged release of `cascode` (the library) and `cascode_web` (its pages).

- **The loop**: an input goes down the levels (exact cache, rule match, nearest case, skills, System 2, abstain); each
  answers or abstains. Decisions, taught answers and outcomes go into an append-only, hash-chained ledger.
- **Skills**: the System 1 skill standard v0.1, with rules, trees and operators that a
  rule, a classifier or a model fills, and a check of an operator's answers in use.
- **System 2**: a language model behind an OpenAI-compatible gateway, in Cascode's own loop or a harness over the Agent
  Client Protocol; tools, MCP tools, sub-agents, caps on steps, tokens and time, recipes, private tasks, labels.
- **Hooks**, **sessions**, events from other sources, a source that follows a graph's changes, memory in Graphboard,
  and a picture of what is active now.
- **Pages**: a chat, the decisions and each run's steps, mounted in a Phoenix app or alone, with a small JSON API.
- **Examples**: `examples/offline.exs` (no model), `examples/ask.exs`, `web/examples/page.exs`.

Needs Elixir 1.18 and Erlang/OTP 27.
