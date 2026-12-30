# Cascode

Cascode is a realtime, event-driven harness for agents, as an Elixir library. An agent lives in an environment: messages, files, timers and
what other programs post reach it as events, and it answers or acts. You can start with a language model alone, and put faster ways in front
of it as you find out what comes again and again. Each event goes down the cheap ways first, and the model is asked only when none of them answers. Every decision, and every step the model took, goes into a ledger: a file
of one JSON line each, chained by hashes, so a changed line is found.

The levels, in order: an exact cache, rules, the nearest earlier case, skills (decision trees kept beside an
[Agent Skill](https://agentskills.io)), a function of your own, then the model ("System 2"), which runs tools and sub-agents. Each level answers
or abstains. You choose which levels there are.

It is for Elixir programmers who build an assistant or an agent that gets much the same inputs again and again, and who
want to see why each got its answer. The cheap levels know only what they are given: rules you write, skills a person
reviewed, and answers that your code or a person taught. Nothing is learned unless your program asks for it.

## Try it

You need git, Elixir 1.18 and Erlang/OTP 27 ([how to install them](https://elixir-lang.org/install.html)). In a new project:

```sh
mix new try_cascode && cd try_cascode
```

In `mix.exs`, in place of the `deps` that are there (the library itself has no dependencies):

```elixir
defp deps do
  [{:cascode, git: "https://github.com/OpenReplicant/Cascode", tag: "v0.1.0"}]
end
```

That is the first release ([what is in it](CHANGELOG.md)). For what came after it, take `branch: "main"`.

```sh
mix deps.get
mix run deps/cascode/examples/offline.exs
```

That needs no model and no key. A rule answers one question, a scripted model answers another, a person's word is
taught, and the same question is then answered from the cache. It prints the ledger:

```text
1  decision   tier=rule_match  action=send_hours  confidence=1.0
2  run        
3  step       step=model
4  run_end    reason=done
5  candidate  
6  decision   tier=system2  action=refund  confidence=0.7
7  taught     source=person
8  decision   tier=exact_cache  action=refund  confidence=0.85
```

## In your code

Save as `decide.exs` and `mix run decide.exs`:

```elixir
rules = [%{"when" => %{"field" => "text", "matches" => "(?i)refund"}, "action" => "refund", "confidence" => 0.9}]

{:ok, loop} =
  Cascode.new(ledger_path: "var/ledger.jsonl", tiers: [{Cascode.Tier.ExactCache, []}, {Cascode.Tier.RuleMatch, rules: rules}])

{decision, loop} = Cascode.decide(loop, %{"text" => "refund order 7"})
IO.inspect({decision["tier"], decision["action"]})    # {"rule_match", "refund"}

input = %{"text" => "where is order 7?"}
{decision, loop} = Cascode.decide(loop, input)
IO.inspect(decision["tier"])                          # "abstain" on the first run: nothing here knows it
{:ok, loop} = Cascode.teach(loop, input, %{"action" => "look_up", "confidence" => 0.9}, "person")
{decision, _loop} = Cascode.decide(loop, input)
IO.inspect({decision["tier"], decision["action"]})    # {"exact_cache", "look_up"}
```

## With a model

Any server that speaks the OpenAI chat API will do, on your machine or elsewhere. The model's
server is reached over `http://` only, so for a service that wants `https://`, run a gateway or proxy on your side.

```sh
export CASCODE_GATEWAY=http://127.0.0.1:8080/v1   # your server's address, up to /v1
export CASCODE_MODEL=my-model                     # the model's name there
export CASCODE_API_KEY=                           # set it if the server asks for one
mix run deps/cascode/examples/ask.exs "Name three prime numbers."
```

A task is private unless its input says `"private" => false`, and a private task goes only to the providers you name in
`:local`. The examples say their input is not private; [the guide](docs/guide.md#recipes-and-privacy) has the rest.

## With a web page

`cascode_web` is a second package in this repository. It shows the environments that run, what each senses and does, its
events and decisions as they happen, and a chat for one with a person in it. Use this dependency in place of the one above (it brings `cascode` along):

```elixir
defp deps do
  [{:cascode_web, git: "https://github.com/OpenReplicant/Cascode", tag: "v0.1.0", subdir: "web"}]
end
```

```sh
mix deps.get
export PAGE_PASSWORD=$(openssl rand -hex 12); echo $PAGE_PASSWORD
mix run deps/cascode_web/web/examples/page.exs
```

The first time, Mix asks to install Hex and rebar. Then open <http://127.0.0.1:8110> and sign in with any name and that password. Two
environments run, without a model or a key:

- **Assistant**, a chat. Without `CASCODE_MODEL` it answers only its one rule (ask about "opening hours"); with the settings
  above it asks your model.
- **Services watched**, which is no chat. Two made-up services are looked at. One stops every minute and a rule has it started again; for the other a
  person is asked first. With "Try an event" you see which level would answer an event, and what would be done, before anything is.

![One environment as a map: what it senses, who decides, what the model has and what it does. A question is being answered, so the parts it went through are lit; beside the map, the model's settings](docs/environments.png)

The map shows all parts of an environment. What an event goes through lights up; a part you pick is set beside it.

Under "Design" is the whole cascade, every rule and every step of a skill, to change by hand or by asking a model. A change is tried on the last events
before you save it, and the environment starts again with it.

![The design of an environment: each rule and step of a skill as a map, with how many events went there. A model was asked to turn three rules into a skill, and it was saved](docs/design.png)

## Your own environment

An environment is one JSON file: what the loop senses (a person, a web address, a file or folder, a timer, events that another program
posts), how old an event may be, what is never written down, what may be done and what of that needs a person's yes, which
levels answer, and the agent in it: its model, prompt, tools, files, memory and helpers.

```elixir
{Cascode.Environment, from: "environments/watch.json"}
```

[docs/environments.md](docs/environments.md) shows how to write one, and what a voice or a camera would need.

## A model that thinks while nobody speaks

With a [llama.cpp](https://github.com/ggml-org/llama.cpp) server of your own, the model that talks can use the silence after its reply. It asks itself what it promised, what it learned and what it got wrong, over the talk that it
still has in its cache, and stops at your first word. The answers are events, on which your rules decide.

```sh
llama-server -m MODEL.gguf --parallel 2 --kv-unified -c 16384 --port 8080
mix run deps/cascode/examples/between.exs http://127.0.0.1:8080
```

[docs/between.md](docs/between.md) shows a run and what it costs: with a model of 26 billion parameters on a card of 8 GB, nothing that the next reply would show.

## Built with Cascode

- [Morphogen](https://github.com/OpenReplicant/Morphogen) maps a system, tests changes to it and proposes the better ones. The loops that it watches run on Cascode, which it brings along as a library, and one of its demos
  ([an agent under attack](https://github.com/OpenReplicant/Morphogen/tree/main/demos/attack-trial/cascode)) tries Cascode's guard against text from strangers.
- [Substrate](https://github.com/OpenReplicant/Substrate) is an assistant on your own machine, and a starter for building yours. Its agent is one Cascode environment, described in a file.

Have you built something? Open an issue with a link and a sentence on how it uses Cascode.

**What belongs where.** The base is what nearly every agent needs: events, conditions, the levels, the ledger, sessions, the board. What only some need is a module beside it that nothing else depends on, such as the parts for
real time, the pages in `web/`, or the server for Claude Code. A demo is small and runs in a minute. Everything larger is a project of its own.

## What is young

- Names and the ledger's entries may still change between versions before 1.0; the [changelog](CHANGELOG.md) says so when they do.
- The parts for real time, `Cascode.Parameter`, `Cascode.Learn` and `Cascode.Expect` are young. They were tried with one model on one machine.
- `Cascode.Chunk`, `Regression`, `Dynamics`, `Rehearsal` and `Handoff` are the youngest: one program uses them so far, which plays live-coded music.
- Tested on Linux with Elixir 1.18.4 and OTP 27.3.4 only. Not on Hex.
- Text from strangers (a web page, a mail) can steer a model. Mark what brings it, and what acts after it waits for a person's yes
  ([the guide](docs/guide.md#text-from-strangers)). What is not marked is not guarded.
- Nothing here grades answers. Teaching the cheap levels is a call you make.
- The pages serve plain HTTP with one password, on 127.0.0.1. Put a proxy with TLS in front for anything else.
- Privacy rests on what you configure: which providers are local, and which sources are open.
- The other harnesses that can run System 2 (OpenCode, Qwen Code, Claude Code) were checked with one version each. Goose was checked on its own over the same
  protocol, not yet when started by Cascode.

## Read on

- [docs/environments.md](docs/environments.md): describing an environment in a file.
- [docs/guide.md](docs/guide.md): skills, System 2, privacy, text from strangers, hooks, sessions, events, the graph, real time, numbers that are learned.
- [docs/between.md](docs/between.md): a model that thinks between the turns, with what we measured.
- [docs/claude-server.md](docs/claude-server.md): your own programs use Claude through your own Claude Code; for one person only.
- [web/README.md](web/README.md): the pages and their JSON API.
- [cascade-skills/standard.md](cascade-skills/standard.md): the skill format.
- [CHANGELOG.md](CHANGELOG.md).
- To work on it: `mix test` here, and `mix deps.get`, then `mix test`, in `web/`. The tests are offline.

Cascode also works with [Graphboard](https://github.com/OpenReplicant/Graphboard) as its memory;
[Substrate](https://github.com/OpenReplicant/Substrate) runs them together with the rest of the suite.

The earlier Python version, with its design notes and results, is at the tag
[`archive/python-1`](https://github.com/OpenReplicant/Cascode/tree/archive/python-1). MIT licence ([LICENSE](LICENSE)). The maps
on the pages are drawn by [G6](https://github.com/antvis/G6), which is in this repository under its own [MIT licence](web/priv/static/g6/LICENSE).
