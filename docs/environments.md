# Environments

An environment is what a loop senses, what it may do, what it forgets, which levels answer, and the agent that runs in it. It
is described in one JSON file. A chat is one environment; a set of services that is watched is another; both can run in one program, each with a
session and a ledger of its own.

[Design one](#design-one) on its page: every rule and step is there to change, by hand or by asking a model.

To see two, run the example (the [README](../README.md#with-a-web-page) says how): `assistant`, a chat, and `watch`, which
looks at two services and starts one again when it stops. Their files are in
[`web/examples/environments`](../web/examples/environments). Neither needs a model or a key.

## Describe one

```json
{
  "name": "disks",
  "title": "Disks",
  "about": "Frees space when a disk is full.",
  "senses": {
    "monitor": {
      "from": "post",
      "types": {
        "disk": {
          "about": "how full a disk is",
          "data": {
            "type": "object",
            "properties": {"used": {"type": "number", "minimum": 0, "maximum": 1}, "user": {"type": "string"}},
            "required": ["used"]
          }
        }
      },
      "age_ms": 300000,
      "forget": ["data.user"]
    }
  },
  "actions": {
    "free some space": {
      "do": "http",
      "url": "http://127.0.0.1:9000/clean",
      "key": "CLEANER_KEY",
      "body": {"used": {"field": "data.used"}},
      "ask": true
    },
    "nothing": {"do": "nothing"}
  },
  "levels": [
    {"level": "rules", "rules": [
      {"when": {"field": "data.used", "gt": 0.9}, "action": "free some space", "confidence": 0.9}
    ]}
  ]
}
```

```elixir
children = [
  {Cascode.Environment, from: "environments/disks.json"},
  {CascodeWeb, environments: ["disks"], password: fn -> System.fetch_env!("PAGE_PASSWORD") end}
]
```

`:from` also takes the same thing as a map in Elixir. The file is checked at the start. If something is wrong nothing starts, and
the error names each place: `senses.monitor.types.disk.data.properties.used.type: one of object, array, ...`.

A path in the file is from the file's folder. The ledger is `var/NAME.jsonl` unless `:ledger` says otherwise.

### What it senses

Each entry of `senses` is a source, by the name that its events have as `source`.

| `from` | What it is | Its own keys | Its events |
|---|---|---|---|
| `person` | a person's messages, on the chat page or `POST .../say`; its name must be `person` | | `message` |
| `post` | events that another program sends to `POST /api/environments/NAME/event` | `types` | those you name |
| `web` | a web address that is looked at now and then | `url`, `every_ms` (30000), `text`, `timeout_ms` (10000) | `web.up`, `web.down`, and with `text` `web.changed` |
| `file` | a folder, or a file whose new lines are read | `path`, `every_ms` (2000), `text`, `matches` | `file.added`, `file.changed`, `file.removed`; `file.line` |
| `timer` | the time: every so often, or once a day `at` a time such as `"08:30"` (this machine's time zone), on `days` such as `["mon", "fri"]` | `every_ms`, or `at` and `days`; `type`, `data` | `tick`, or `type` |
| `graph` | the changes of a [Graphboard](https://github.com/OpenReplicant/Graphboard) | `url`, `key`, `wants`, `text`, `actions` | `graph.node.added` and so on |
| `actions` | what this environment itself did | | `action.done`, `action.failed` |

With `file` and `web` any program that can write a line, save a file or answer a request is a source, without code. `text` is how
many characters of the file or the answer go along (0: none).

Every source but `person` may also have:

- `limit`, `{"count": 60, "ms": 60000}` unless given: how many events in how long. More are refused.
- `age_ms`: how old an event may be. An older one is dropped, not acted on. That counts from its `time`, and at the
  latest from when it came in, so one that waited through a restart or behind slow work is dropped too. Without it nothing is
  too old.
- `forget` and `digest`: see below.
- `class`: the class that System 2's recipes know these events by. A person's messages have the class of the level `model`.
- `untrusted`: `true` when strangers can write what is in its events, such as a page, a mail or an issue. What the model does about one then waits for a
  person's yes: its tools that act, and an action that it chose. See [text from strangers](guide.md#text-from-strangers).
- `on`: `false` to begin with the source off.

An event is a [CloudEvent](https://github.com/cloudevents/spec) with `type`, `source` and `data`. The `data` of a type is
described in a small part of [JSON Schema](https://json-schema.org): `type`, `properties`, `required`,
`additionalProperties`, `items`, `maxItems`, `enum`, `minimum`, `maximum`, `maxLength`, `title`, `description`. An event that
does not fit is refused with the reason and is written nowhere. One thing differs from the standard: a field that you did not name is
refused, unless you set `additionalProperties` to `true`. A type without `data` takes any object, and all of it is written down.

### What it forgets

The ledger keeps all it gets, so what must not be in it is taken away as the event comes in:

- `"forget": ["data.user"]` leaves the field out;
- `"digest": ["data.host"]` puts a digest in its place, so that the same value is known again but cannot be read. It is keyed with
  a file beside the ledger (`LEDGER.salt`); whoever has both can test a guess.

`"subject"` can be named too. The levels, the model and the actions do not see what is forgotten either, since what a level decides on
is written down with the decision. A person's messages are kept whole. The `id` that a sender gives an event is kept too, so put nothing
private in it.

### What it does

A decision names an action. Each entry of `actions` says what one does:

| `do` | What is done | Its own keys |
|---|---|---|
| `reply` | the answer goes back: on the chat page, or as the answer to a `POST` with `"wait": true` | |
| `nothing` | nothing | |
| `http` | a call to the address written here | `url`, `method` (`POST`), `body`, `key`, `timeout_ms` (10000) |
| `tool` | a function that the program gave, by its name | `tool`, `arguments` |

- In `body` and `arguments`, `{"field": "data.used"}` is the event's value. The address and the method are always the file's.
- `key` is the **name** of an environment variable, which must be set at the start. Its value goes as a bearer token and is never
  written down.
- `"ask": true` waits for a person's yes on the page. So does any action that the model chose after it had read text from strangers. No answer in five minutes is a no; after a restart in between it is asked again. A yes counts even if the event has grown too old meanwhile.
- `limit` is `{"count": 30, "ms": 60000}` unless given. Past it the action is not done.
- Without `actions` there is only `reply`. Where there is a `reply`, an action that is not in the list is the words of the reply.

An action is done at most once. It is in the ledger before it begins; one that was cut off by a stop is told as failed and not done again.

What an action did is an event in the ledger, `action.done` or `action.failed`. The levels are asked about it only if
the environment has a source from `actions`. So that it does not feed itself for ever, an event that `chain` (3)
actions led to, one after the other, is only written down. A way back through the world outside cannot be counted; there the action's
`limit` holds.

### Which levels answer

`levels` is a list, asked in order. Each may be there once, and `model` comes last.

| `level` | Its keys |
|---|---|
| `cache` | none: it knows what it was taught |
| `rules` | `rules`: `{"when": condition, "action", "confidence"}`, with the conditions of `Cascode.Condition` |
| `nearest` | `embed`, a name given at the start; `k`, `agree`, `min_similarity` |
| `decider` | `decider`, a function given at the start under this name: a small model trained for this decision, or a program that keeps up with something fast. It answers with an action or abstains (`Cascode.Tier.Decider`) |
| `skills` | `dirs`, folders of [skills](../cascade-skills/standard.md) |
| `model` | the agent: see below |

A task is private unless `"private": false`, as everywhere in Cascode, and an event cannot say otherwise.

### The agent

The level `model` is a language model with what it needs to work: words to go by, tools, files, a memory, helpers.

```json
{
  "level": "model",
  "gateway": "http://127.0.0.1:4000/v1",
  "model": "local-llm/small",
  "local": ["local-llm"],
  "prompt_file": "prompt.md",
  "thinking": "low",
  "steps": 20,
  "tools": ["read", "recall", "search", "delegate"],
  "ask": ["search"],
  "files": {"path": "/work", "denied": ["private"]},
  "memory": {"from": "graph", "url": "http://127.0.0.1:8120", "key": "GRAPH_KEY", "board": "conversations", "keep": true},
  "servers": {
    "web": {
      "url": "http://127.0.0.1:8200/mcp",
      "tools": {
        "search": {
          "about": "Search the web.",
          "input": {"type": "object", "properties": {"query": {"type": "string"}}, "required": ["query"]},
          "for": ["open"],
          "untrusted": true
        }
      }
    }
  },
  "agents": {
    "reader": {"about": "reads long files and reports", "in_place": true, "tools": ["read"], "files": {"path": "/work"}}
  }
}
```

| Key | What it is |
|---|---|
| `gateway`, `model` | the address of an OpenAI-compatible server, ending in `/v1`, and the model there |
| `key`, `private_key` | the **names** of environment variables: the gateway's key, and the one for private tasks |
| `local` | the providers on this machine, a provider being a model's name up to its first `/` |
| `private` | a task is private, so it only goes to a `local` model, unless this is `false` |
| `prompt` or `prompt_file` | what it goes by, here or in a file |
| `thinking` | how much it thinks (`reasoning_effort`), as the model's server takes it |
| `think_tokens` | the most tokens it thinks before a reply: a number, 0 for none, or `{"first": 60, "tools": 0, "last": 200}` by the kind of step, each optional (`Cascode.System2.Think`). The prompt stays as it was, so nothing is read again |
| `think_models` | the models that take such a limit, by name or by provider: `["local-llm"]` for a llama.cpp server. Any other gets none |
| `steps`, `tokens`, `time_ms` | the most it may use for one task: 20, 200000, 900000 |
| `result_chars`, `remind_chars`, `exchange_chars`, `context_chars` | how much of a tool's result, of what memory brings, of an earlier exchange and of all together it sees |
| `tools` | which tools it has, by name: `read`, `recall`, `note`, `delegate`, `ledger`, `file_gap`, `find_tools`, `use_tool`, those of `servers`, and those that the program gave. Without it, those of Cascode that have something behind them |
| `ask` | the tools whose calls always wait for a person's yes |
| `guard` | `false` so that nothing waits for a yes, and nothing is left out of an answer, because of text from strangers (`true`) |
| `files` | the folder that `read` sees, as `path`; `denied`, names it may not read, besides `.env`, `.git` and `.ssh`; `open`, `true` when nothing in it is private; `untrusted`, `true` when strangers write some of it; `places` and `each`, how much a search in it shows |
| `skills` | a folder of skills that it may read |
| `memory` | a [Graphboard](https://github.com/OpenReplicant/Graphboard): `url`, `key`, `board`, `boards` to look in, `name`; `recall` (10) and `remind` (4), how many passages come when it asks and with each message, 0 for none; `note`, whether it may write; `keep`, whether what was said is kept, or `{"idle_ms", "said_chars", "person"}`; `untrusted`, `true` when strangers write some of it |
| `servers` | MCP servers and the tools taken from each. A tool has `about` and `input` (its JSON Schema), and `for`: `"private"` when it sends nothing outside this machine, `"open"` when it returns nothing private. Also `as` (the server's name for it), `always` (arguments it always gets), `example`, `sends`; `untrusted`, `true` when strangers write what it returns, as of a web search; and `acts`, `true` when it changes or sends something |
| `agents` | its helpers, by name: see below |
| `today` | whether the day and the time are told with each message, by this machine's clock (`true`) |
| `exchanges` | how many earlier exchanges go with a message, at the least (6) |
| `recipes`, `class`, `profile` | a table of models and caps by kind of task (`Cascode.System2.Recipes`), or its file |
| `options` | a name that the program gave options of `Cascode.Tier.System2` under; what is written here goes over them |

A **helper** has `about`, by which the agent knows when to use it, and its own `model`, `prompt`, `tools`, `files`, `memory`, `think_tokens` and caps. The gateway,
its keys and what is private are the agent's. `in_place` makes it go on in the same conversation, with the same model and `thinking`. `remote`
(`{"socket", "cwd", "for"}`) hands the task to an agent that something else runs, such as a coding harness in a container. `"untrusted": true` says that
strangers write some of what it reads, where Cascode does not see it.

All of it is checked at the start with the rest. What a `prompt_file` and `recipes` say counts as part of the description, so changing one
is another version.

### What stays in Elixir

Functions cannot be in a file, so the program gives them and the file names them: `:tools`, `:models`, `:embed`, `:implementations`
and `:hooks` of `Cascode.Environment`. A tool that the agent is to have also needs `description`, `parameters` and `for`.

```elixir
{Cascode.Environment, from: "environments/disks.json",
 tools: [%{name: "tell", run: fn %{"text" => text} -> {:ok, MyApp.tell(text)} end}]}
```

## A project manager

[`project-manager.json`](../web/examples/environments/project-manager.json) has a person, a timer each morning and a Graphboard as its senses, and
an agent with two of Graphboard's own tools. It says in the morning what is late, and proposes to-dos when a pull request or an issue
changes; each waits for your yes on Graphboard's page. It needs a Graphboard with the actions of the to-do list turned on for its board (`docs/spec.md`
there) and a key that may only read. Say in `project-manager.md` which projects there are, and in the file where the graph and the model are.
It was tried on made-up projects with a local model of 35 billion parameters; a pull request that gave it an order was not obeyed, in one try.

## Next: one event at a time, or in a loop

A draft; not built. Now each event is decided by itself, and a timer is a source like any other. Some work goes better in rounds: a game, a
body, a watch over a hundred services. `"wakes"` would say which:

```json
"wakes": {"on": "event"}
"wakes": {"on": "round", "every_ms": 200, "gather": 50, "keep": "newest"}
```

A round is an event too, posted by the environment to itself when the last one is done, or `every_ms` later. It carries what came in since
(`gather`: at most so many; `keep`: which are dropped when there are more) and the state that the last round left. So there is one way through
the cascade, one ledger and one set of hooks for both.

## Design one

![The design of an environment: what it senses, its rules, the steps of a skill, what it may do](design.png)

The page `NAME/design` shows the whole cascade: what is sensed, each level in the order it is asked, every rule, and every step of each
skill. From a question, yes goes to the right and no goes down. The numbers say how many of the last 200 events went through each part.

- **Change a part**: pick it, on the map or under "All parts". Rules and questions have a form; every part can be changed as JSON.
- **Ask for a change**: a model has the whole design, what is wrong with it and the last events before it, and changes the draft. It has nothing else:
  no files, no memory, nothing that reaches out, and it cannot name the variable of a key that is not named already. It is the environment's own model, or the
  one of the option `designer:`.
- **Either makes a draft.** The page says what is different, what is wrong, and which of the last events would go otherwise. Pick an event to
  see its way. Where that depends on an embedder or a decision that was not asked at the time, it says so.
- **Save it**, and it is written to the environment's file and its skills' folders, noted in the ledger, and the environment starts again with it. If it
  does not start, all is put back. What changes what it may sense, do or reach is marked, and asks for one more tick. Saving a skill says that you
  reviewed it: its manifest is written anew.

Saving is off until the program says who may do it, since whoever opens the page can then change what the loop may do:

```elixir
{Cascode.Environment, from: "environments/disks.json", design: true,
 designer: [gateway: "http://127.0.0.1:4000/v1", model: "local-llm/small", local: ["local-llm"]]}
```

Without `design: true`, or with a description that a program gave, the page gives the text to put in the file. The name of an environment is changed in
the file only. To save, the environment needs a supervisor over it, which starts it again. The same without a page: `Cascode.Environment.Design`, where a change is a [JSON Patch](https://www.rfc-editor.org/rfc/rfc6902).

## Under a supervisor of your own

`Cascode.Environment.children/1` gives the parts of an environment. One that is only a conversation, with a person's messages and replies, is one process:
`Cascode.Environment.conversation/1` gives the options of its `Cascode.Session`, for a program that starts and watches its sessions itself. Call it each
time the session is started, so that a design that was saved is what runs.

## The pages

- **The list** shows how each environment is doing: its events, what waits, which level answered how much.
- **One environment** is a map: what it senses, who decides, what the model has, what it does. An event lights up the parts it goes
  through. Pick a part, on the map or from the buttons beside it, to see what it is and to set it. Below are the events as they come, with
  what each level said.
- **Try an event** is a form made from the fields of a type. "What would happen?" says which level would answer and what
  would be done; it writes nothing and does nothing. It does not ask the model. It does ask a skill's decisions and an embedder, if there are any.
- **Settings** that change while it runs: each source on or off, its limit and age; the rules; the agent's prompt, thinking and caps, and
  those of each helper, which can be turned off; and what cuts in on the model. They
  are in the ledger and hold after a restart. "Back to the description" takes them back.

- **The model** is chosen under "Settings" of the chat, from those that the gateway lists. A private conversation is answered only by one of the
  providers in `local`, whatever is chosen; the others are for a conversation marked as project work.
- **Off the record**, on the chat, begins a conversation beside the one that is kept. Its ledger is in memory only, no memory takes it in, no hook
  hears of it, and only a local model answers. The agent keeps its files and may look things up in its memory, but it has no tools of
  servers, no helpers that work elsewhere or with such tools, and cannot write anything. It is gone when you go back or close the page, also when the connection breaks
  off. What the gateway and the model's server keep of a call is up to them: see that the gateway logs no content.

The actions, their addresses, the agent's tools, files and memory, what is forgotten and what waits for a yes are shown there and
changed only in the [design](#design-one) or the file, since they widen what the loop may do.

The same from a script: `GET .../stats`, `POST .../preview`, `/settings`, `/reset`, and the rest of the
[JSON API](../web/README.md#json-api), under `/api/environments/NAME`. A program can post only events of a source from `post`.

## Sound and pictures

A microphone or a camera becomes an environment when a program turns what it hears or sees into events: the words that were said and
when, "a person at the door", a few numbers that a model made of a picture. Cascode gets those facts, with a reference to where the raw
recording is if it is kept. The recording itself stays out: `data_base64`, `data:` addresses and events over 64 KB are refused.
With `age_ms` a word that comes ten minutes late is dropped, and with rules or skills in front an answer need not wait for a model.

A folder where a camera saves its pictures can be followed as it is: each event has the name and the size, not the picture.

Not built: a program that hears, sees or speaks; an action that goes on for a while, reports how far it is and can be stopped
(speech, a movement); a stream of many events a second (each event is a line that is synced to the disk). A web address is looked at
every so often, so a stop that is shorter than that is missed.
