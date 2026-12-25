# Environments

An environment is what a loop senses, what it may do, what it forgets and which levels answer. It is described in one
JSON file. A chat is one environment; a set of services that is watched is another; both can run in one program, each with a
session and a ledger of its own.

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
| `timer` | the time | `every_ms`, `type`, `data` | `tick`, or `type` |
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
- `class`: the class that System 2's recipes know these events by.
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
- `"ask": true` waits for a person's yes on the page. No answer in five minutes is a no; after a restart in between it is asked again. A yes counts even if the event has grown too old meanwhile.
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
| `skills` | `dirs`, folders of [skills](../s1-specs/skill-standard.md) |
| `model` | `gateway` and `model`, or `options`, a name given at the start; `key` and `private_key` (names of environment variables), `local`, `private`, `prompt`, `steps`, `tokens`, `time_ms` |

A task is private unless `"private": false`, as everywhere in Cascode, and an event cannot say otherwise.

### What stays in Elixir

Functions cannot be in a file, so the program gives them and the file names them: `:tools`, `:models`, `:embed`, `:operators`
and `:hooks` of `Cascode.Environment`.

```elixir
{Cascode.Environment, from: "environments/disks.json",
 tools: [%{name: "tell", run: fn %{"text" => text} -> {:ok, MyApp.tell(text)} end}]}
```

## The pages

- **The list** shows how each environment is doing: its events, what waits, which level answered how much.
- **One environment** shows its events as they come with what each level said, and all of its description.
- **Try an event** is a form made from the fields of a type. "What would happen?" says which level would answer and what
  would be done; it writes nothing and does nothing. It does not ask the model. It does ask a skill's operators and an embedder, if there are any.
- **Settings** that change while it runs: each source on or off, its limit and age, the rules, and what cuts in on the model. They
  are in the ledger and hold after a restart. "Back to the description" takes them back.

The actions, their addresses, what is forgotten and what waits for a yes are shown there and changed only in the file, since they
widen what the loop may do.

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
