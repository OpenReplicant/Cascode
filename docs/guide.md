# Guide

What the library does, part by part. To start, see the [README](../README.md). The code blocks here are fragments: they
show the calls and assume your own `path`, `key`, models and functions. Each module's documentation has all its options.

## The loop

Cascode is an Elixir library: it takes one input and returns a decision. The input goes down the tiers (exact cache, rule match, nearest case, skills, System 2, abstain), each answering
with a confidence or abstaining, and every decision, every answer taught to the tiers and every outcome goes into an
append-only, hash-chained ledger. The loop is a value, which whatever runs it holds; its ledger is a process, the file's one
writer, which several may append to and follow.

```elixir
{:ok, loop} = Cascode.new(ledger_path: "var/ledger.jsonl")
{decision, loop} = Cascode.decide(loop, %{"text" => "refund order 7"})
{:ok, loop} = Cascode.teach(loop, input, %{"action" => "refund", "confidence" => 0.9}, "system2")
```

`test/replay_test.exs` replays `test/fixtures/python_replay.jsonl`, recorded with the Python version's
ExactCache and NearestCase (`scripts/replay/record_python_ledger.py`, at the tag `archive/python-2`), and expects the same decision at every step.

## Skills

**Skills** follow the [skill standard v0.2](../cascade-skills/standard.md): an Agent Skill plus an optional `cascade/`
folder with its triggers, a rule or tree fast-path and the hashes of both. The skills tier compiles them to match
clauses when the loop opens, and leaves out a skill whose files have changed since they were reviewed. A tree may also ask
a decision (`Cascode.Decision`): a bounded question that a rule, a classifier or a model answers, or is not sure of:

```elixir
{:ok, loop} = Cascode.new(ledger_path: "var/ledger.jsonl",
                          tiers: [{Cascode.Tier.ExactCache, []}, {Cascode.Tier.Skills, dirs: ["path/to/order-desk"]}])
```

A skill that is more than one answer can be a flow of steps, `cascade/process.json`: tools, decisions, texts that a model writes, a person's yes, and what
follows when a step fails or nobody is sure. `Cascode.Process.run/3` runs it with the tools and the implementations that it is given, and what it cannot do it hands
over with all that was done so far ([the standard](../cascade-skills/standard.md#processjson)). No level of the loop does that by itself yet.

A skill can also be a small job beside a conversation, `cascade/job.json`: it runs in a context of its own, so the conversation is not filled with it
([the standard](../cascade-skills/standard.md#jobjson)). `Cascode.Job.run/5` runs it on a `Cascode.Slot`, one of the parallel slots of a llama.cpp server. With a gate
the slot gives way while the conversation needs the model, and goes on from its last word. `Cascode.Card` reads a JSON answer while it is being written, so that each
value is acted on at once. A program puts these together; no level of the loop does yet.

An action can also be work: with `starts: %{"lookup" => "reader"}` that answer does not end the decision, but has System 2
start its sub-agent `reader` with the message as the brief, before the model's first turn. The model goes on from the
report (or, with `{"reader", :answer}`, the report is the answer), and keeps every tool it had, so a wrong step costs
time and takes nothing away. It is the call the model would have made: the same hooks, caps, privacy and ledger entries,
under whichever backend.

A classifier's cuts were set on examples, and inputs change. With `check` a set share of what a decision says is judged again
later, by a second implementation, a language model or a person, and an output that no longer agrees often enough is not said
any more, so the levels after it take over until someone sets it right (`Cascode.Decision.Check`, and the standard's
[section on it](../cascade-skills/standard.md#checking-a-decision-in-use)):

```elixir
check = [share: 0.1, target: 0.9, judge: [run: {MyLLM, :ask, []}, by: "qwen-27b", for: [:private, :open]]]
{Cascode.Tier.Skills, dirs: ["skills/look-up"], implementations: %{"needs-lookup" => implementation ++ [check: check]}}

%{judged: 12, stopped: []} = Cascode.Decision.Check.run(loop)      # now and then, beside the loop
[%{"decision" => 41, "input" => _} | _] = Cascode.Decision.Check.waiting(loop)     # what waits for a person's word
:ok = Cascode.Decision.Check.resume(loop, "needs-lookup", "lookup", "person")      # after a stop
```

`priv/skills/` holds System 2's starter skills (`brief`, `recall`, `note`, `plan-then-check`, `report`,
`propose-capability`). They are plain Agent Skills, written for System 2's tools.

## System 2: the language model

**System 2** is the last tier: an LLM agent, asked when every tier before it abstained. Its loop (ask the model, run the
tools it calls, ask again) is Cascode's own by default, and needs nothing but a gateway. A harness can run it instead,
over the [Agent Client Protocol](https://agentclientprotocol.com): Goose is the one to take (`backend: {:acp, goose: [cmd: ...]}`, and the same gives
Claude Code for Anthropic's own models), and OpenCode (checked with 1.19.6), Qwen Code (0.30.6)
and Claude Code (2.1.355, on a model of its own, so never for a private task) are there, and another is a module with one function (`Cascode.System2.Backend`). A sub-agent can also be an agent that runs elsewhere
with tools and a model of its own, such as a coding harness in a container, reached over the same protocol at a Unix socket
(`Cascode.System2.Remote`): its steps and its patch go into the ledger, and nothing is applied.

Which to take: a harness for a job that is handed over and comes back done; Cascode's own loop where a person is in the talk, since it
can be steered in the middle. The first two work with a harness as well, where what is added waits until it has ended its turn:

| Call (`Cascode.Session`, or `Cascode` with the process that decides) | What it does |
| --- | --- |
| `hold/1`, `go_on/1` | no more of the reply is shown and no tool runs until it may go on; the time does not count |
| `add/2` | one more message for the work under way, read before its next turn |
| `interrupt/2` with what was heard | stops it. What was heard stands as said, and the next message goes with what was not, and with the tools that were at work |

The loop also asks a model once that ends without a word after a tool, and does not run a call a fourth time that returned the same three times.

```elixir
system2 = {Cascode.Tier.System2,
           gateway: "http://127.0.0.1:8090/v1", api_key: key, private_key: local_key,
           recipes: "recipes.json", workspace: "path/to/files", skills: "priv/skills", actions: ["ship", "hold"]}

{:ok, loop} = Cascode.new(ledger_path: "var/ledger.jsonl", tiers: [{Cascode.Tier.ExactCache, []}, system2])
```

Each decision is one run, in an empty folder with a home of its own, so nothing carries over from the last. The backend
reaches the model and the tools only through Cascode, which counts every model call against the run's caps (steps,
tokens, time), keeps the gateway's key to itself, and writes each reply and tool call to the ledger. The tools are
`read` (a file, a folder, or the lines that hold a text), `recall`, `note`, `delegate`, `ledger` and `file_gap`, as far as
they are configured; any other tool is found with `find_tools` and called with `use_tool`. Other tools come from the
`catalog`, where `Cascode.System2.MCP` puts a tool of an MCP server; one marked `sends` (a web search) gets a private task
only in a run that holds nothing else, so that all it can give away is what it was asked. With `remind`, what memory holds
on a message is looked up as it arrives, without the model's asking (the step is `remind`); `Cascode.System2.Graphboard`
has it, and the hooks that remember each answer once the loop is idle, less those said to be bad; one that is called bad later is forgotten. Another
memory is a few functions of the same shape. A message may come with the exchanges before it (`earlier`); with Cascode's own loop the model gets them as it had them,
its calls and what came back included, so it does not take what it looked up for what it knew. A sub-agent may work **in
place** (`in_place: true`): its prompt and tools are added to the end of the same conversation and taken away again when it
has reported, so a model server with one slot reads nothing twice. The context manager keeps the start of each request
unchanged, so the model server's prompt cache is reused, and shortens old tool results to a pointer into the ledger. An answer is also
recorded as a `candidate`, from which no tier learns until `Cascode.teach/4` is called. The options are in
`Cascode.Tier.System2`; the decision's `by` says what it took (steps, tokens, cost and time, sub-agents included) or, when
it abstained, why; and the tests run it all against a scripted agent and a scripted model.

**How much it thinks** can differ by step. A request's `reasoning_effort` is for the whole conversation: Qwen4's template, for one, says it at
the start of the prompt, so a change has the server read everything again. A limit in tokens is outside the prompt:

```elixir
{Cascode.Tier.System2, think_tokens: [first: 60, tools: 0, last: 200], think_models: ["local-llm"], ...}
```

`first` is the first call of a run, `tools` each one after it, and `last` the last that `steps` allows; one number is for all of them, and what is not
named has no limit. Each sub-agent may have its own, also one in place. It is sent only to the models named in `think_models`, as llama.cpp's
`thinking_budget_tokens`, since another provider may refuse a field it does not know (`Cascode.System2.Think`).

## Recipes and privacy

A **recipe** picks the model, the tools and the caps by the task's class (`"class"` in the input) and the operating
profile in force; the table is a JSON file (`Cascode.System2.Recipes`), and the ledger records the class, the profile,
the model, the cost and the time of each run. **Privacy** is above all of that: a task is private unless its input says
`"private" => false`, and a private task, with its sub-agents, only reaches models of the providers named as local. Each
request is checked as it leaves, and goes with a second key that the gateway holds to local models too. A task that is
not private gets no memory, workspace, tool or ledger entry that may hold private data.

## Labels

**Labels** (`labels: true` on System 2, off by default) let a local model hand public look-ups to a model outside while
what is personal stays here. A program decides what is private, by where it came from; no model does. A conversation is
private until a person marks it as project work, before its first message (`Cascode.Session.mark/1`; the page's button
"Project work"). A source (the
workspace, memory, a tool of the catalog, a sub-agent's report) is private unless it is said to be open (`:open`, or
`for` with `:open`). As soon as something private comes into a marked conversation, an automatic memory reminder too, it
is private until `new/1`, also after a restart. While it is private, a sub-agent or tool whose model or service is
outside this machine is refused in plain words, and the model can use a local one. One that is called gets only its
brief. What goes out is in the ledger first, and `Cascode.sent(path)` lists it: when, to whom, the exact brief, and what
was read.

```elixir
{Cascode.Tier.System2,
 gateway: gateway, api_key: key, private_key: local_key, model: "local-llm/qwen", local: ["local-llm"], labels: true,
 workspace: "/home/me", recall: recall, remind: remind,          # private: not said to be open
 delegates: %{
   "reader" => [description: "reads my files", workspace: "/home/me", tools: ["read"]],
   "look-up" => [description: "looks things up in the public project files; put nothing personal in the brief",
                 model: "anthropic/claude-haiku-5-5", workspace: "/srv/public", open: [:workspace], tools: ["read"]]}}
```

A memory reminder returns the nearest passages, so with a private
memory a project conversation usually turns private at its first message. `remind_open:` is for that: a conversation that
is not private is reminded by it instead, and stays open. Graphboard's takes the boards whose owner set them to it:

```elixir
remind: Cascode.System2.Graphboard.remind(memory),
remind_open: Cascode.System2.Graphboard.remind(memory ++ [boards: ["talk", "projects"], visibility: ["public"]])
```

It goes by what is configured: a folder or a memory said to be open is believed (and memory that keeps the conversations
is not open), so are a provider named in `local` and a backend's `for`; skills and prompts go to whichever model has
them; and what a person writes in a project conversation counts as open. The judges of `Cascode.Decision.Check`, the
embedder of the nearest case and what a memory service calls by itself are not under it.

## Text from strangers

A web page, a paper, a mail or an issue may hold orders, and a model may take them for yours. No prompt stops that for certain. So say where strangers
write, and a program does the rest (`Cascode.System2.Guard`):

```elixir
{Cascode.Tier.System2,
 gateway: gateway, model: "local-llm/qwen", local: ["local-llm"], tools: ["read", "note", "read_mail", "tell", "delegate"],
 workspace: "/srv/papers", untrusted: [:workspace],              # files that others wrote; `:recall` is memory
 catalog: [read_mail, tell],                                     # read_mail has untrusted: true, tell has acts: true
 delegates: %{
   "researcher" => [description: "looks things up on the web", catalog: [web_search], tools: ["web_search"]]}}   # sends: true, untrusted: true
```

Once such text is in a conversation,

- **what acts waits for your yes**: a tool that sends or has `acts: true`, `note`, a brief for a helper that looks things up outside or whose tools are not
  Cascode's, and in an environment an action that the model chose. The page shows what is to be sent and what was read. Without a
  `Cascode.Session`, or when nobody answers, the answer is no;
- **an answer holds no picture and no address that the model made up**, since what shows the answer may fetch it, with something private in it. The
  addresses that were in what was read stay, written out;
- **an answer is not remembered by itself**: `Cascode.System2.Keep` keeps what you wrote.

It stays so until `new/1`, also after a restart, and goes with a helper's brief and report. An event is marked with `"untrusted" => true`, a source with
`untrusted: true`. The ledger says from where it came (`untrusted`).

The guard is on, and does nothing until something is marked, so mark each tool and source that brings what others write: one that is not marked goes
unguarded. `guard: false` turns it off, to see what it changes. Give look-ups to a helper that has nothing else, as above: it goes on reading without asking,
since all it could give away is its brief. In the main agent each further look-up would ask. What the guard cannot do is in the module's text.

`test/guard_test.exs` has the attacks that it holds against, each tried without it too.

## Hooks

**Hooks** (`Cascode.Hooks`) are the places where something else can watch the loop or say no: an input arriving, each
tier, each run and sub-agent, each call to the model and to a tool, the decision. They have Claude Code's names where it
has the same one, and fire whichever backend runs. `ModelText` has a reply's text while it is being written. A process that watches gets messages and can stop nothing; a function
can block, and every block is in the ledger. Neither can change what it sees. `Cascode.interrupt/1` ends the decision a
process is making at once, in the middle of a reply, a tool or a sub-agent.

```elixir
Cascode.new(ledger_path: path, tiers: tiers,
            hooks: [{:all, watcher}, {"PreToolUse", fn e -> if e["tool"] == "note", do: {:block, "read-only"}, else: :ok end}])
```

## Sessions

**A conversation** is a process, `Cascode.Session`, and any interface is a subscriber to it. It stays free to answer while
the loop decides, sends the exchanges before a message along with it, lets a new message cut in on the one being worked
on, and holds the calls that wait for a person's yes. What it shows of a message and its steps (`Cascode.Session.Turn`)
is made from the ledger's lines, so it reads the same live and after a restart.

```elixir
{:ok, session} = Cascode.Session.start_link(loop: [ledger_path: path, tiers: [system2]], ask: ["note"])
%{turns: [], asking: []} = Cascode.Session.subscribe(session)     # then {Cascode.Session, session, change}
{:ok, id} = Cascode.Session.say(session, "Which port does the desktop use?")
%{state: :answered, reply: reply, steps: steps} = Cascode.Session.await(session, id)
:ok = Cascode.Session.rate(session, id, true)
# what came of a decision, from anything that saw it: by its number, or by its event's id and source
{:ok, _seq} = Cascode.Session.outcome(session, %{"event" => "a-1", "source" => "monitor"}, %{"source" => "env", "result" => "good"})
```

The session writes one **outcome** of its own for each decision, as soon as it is made (`Cascode.Session.Outcome`, source
`"session"`): answered, interrupted (and what by), out of a cap, failed or abstained; the time since the event came; the
tokens; and how each sub-agent ended. These are facts without a verdict (no `"result"`), so they change neither what the
levels were taught nor what memory keeps, and a person's word stands whatever else comes in.

## Events

**The environment.** A message is one kind of event. Any source can send the session an event (`Cascode.Session.event/3`,
or `POST /api/event` from another process), in the form of a [CloudEvent](https://github.com/cloudevents/spec) (`type`
and `source` at least). It is in the ledger before the call returns, and its decision names it, so an event that was not
decided when the session stopped waits again after a restart. The levels before System 2 take events at once, beside
whatever System 2 is doing; what they cannot answer waits for System 2, after a person's messages. A source subscribes
with a filter in CloudEvents' own form (`Cascode.Event.Filter`: exact, prefix, suffix, all, any, not) and gets the turns
of its events. Each source may send so many events in a while, and a newer event may take the place of one like it that
waits. How things cut in is a setting a person can change (rules by filter: at once, after a pause that a later message
starts again, or never; and whether only the last of the waiting messages is answered, or each), kept in the ledger.
Besides a person there are the sources `Cascode.Source.Timer`, `Cascode.Source.Graph`, `Cascode.Source.Web` (an address that is
looked at) and `Cascode.Source.Files` (a file or folder that is followed). All of this can be described in one file, with what may be done and what
is never written down: [environments.md](environments.md). The tiers see an event without its
`id` and `time`, so a repeat is decided alike; the decision has what every tier said (`tried`) and the loop's `version`, so that how well a
policy did, and what another would have done, can be worked out later.

```elixir
children = [
  {Cascode.Session, name: :assistant, loop: [ledger_path: path, tiers: tiers, version: "prompt-3"]},
  {Cascode.Source.Timer, session: :assistant, every: :timer.minutes(10), type: "look back"}
]
{:ok, id} = Cascode.Session.event(:assistant, %{"type" => "alert", "source" => "monitor", "data" => %{"disk" => 0.97}})
Cascode.Session.subscribe(:assistant, %{"exact" => %{"source" => "monitor"}})   # the answers to the monitor's events
Cascode.Session.configure(:assistant, %{"messages" => "each"})
```

## A graph: changes, actions, and what is active now

**A graph's changes** can wake it: `Cascode.Source.Graph` follows Graphboard's change stream and sends an event for each
change that is wanted, such as a new node of one type. Many that come together are one event, with their count and the first
of them, so that an import does not cost hundreds of turns. It keeps its place by a cursor that a host can store, which
moves only past what the session took. With `:text` an event carries what the graph says of the thing, and with `:attributes` a class
of its own, so that a recipe without tools can answer it from that alone.

```elixir
{Cascode.Source.Graph, session: :assistant, url: "http://127.0.0.1:8120", key: fn -> File.read!("graph.key") end,
 wants: [%{"what" => "node", "type" => "Discrepancy", "op" => ["added"]}]}
```

**Doing something about it** is a tool, `Cascode.System2.Graphboard.act/1`: what may be done about a thing is said in the graph, the source tells it with
`:actions`, and what the model chooses waits in the graph for the yes of a person. Give the loop's key there no more than to read, and that is all it can do.

```elixir
{Cascode.Tier.System2, catalog: [Cascode.System2.Graphboard.act(url: "http://127.0.0.1:8120", key: key)], recipes: recipes, ...}
# in the recipes, for the class that the source gives its events: "graph change": {"tools": ["act"], ...}
```

**A board** (`Cascode.Board`) is a graph in memory: what is so now, worked out from events, where the ledger is what happened. It stands where a session does, so a
source is pointed at it, and rules (`Cascode.Board.Rule`, plain JSON) say what must be so for the session to be told. It does not matter what came last: the
invoice that became late, the complaint, or the link between them. A rule may want that there is none of something, and may tell when it is over.

```elixir
rules = %{"unhappy" => %{
  "where" => [%{"as" => "invoice", "type" => "Invoice", "when" => %{"field" => "props.status", "eq" => "late"}},
              %{"as" => "customer", "of" => "invoice", "link" => "billed_to"},
              %{"as" => "complaint", "of" => "customer", "link" => "raised_by", "way" => "in", "type" => "Complaint"}],
  "give" => %{"type" => "invoice.unhappy", "data" => %{"text" => "{invoice.name} is late, and {customer.name} says: {complaint.name}"}}}}

children = [
  {Cascode.Session, name: :assistant, loop: loop},
  {Cascode.Board, name: :context, to: :assistant, rules: rules},
  {Cascode.Source.Graph, session: :context, url: "http://127.0.0.1:8120", key: key, wants: [%{"what" => ["node", "edge"]}],
   quiet: 0, each: 500, limit: 500}
]
```

Actors write on it (`add/2`, `remove/2`), are told of each write (`subscribe/1`) and ask it (`find/2` by a pattern, `around/3`, and `text/3` for a prompt). Rules
can be changed while it runs. Nothing is on disk, and the oldest is forgotten. A write costs some 10 to 20 microseconds
with 10,000 things, about 50 with 20 rules that look at the same kind, and some 90 more with attention (measured 2026-12-28 on a Ryzen 7 5700X3D).

**A board that is kept** (`Cascode.Board.Keep`) is written to a Graphboard while it runs, by a process beside it, so the board never waits; and it is loaded from there after a
restart, without telling of the old things again. `types` says which kinds of things are worth it. A rule that was waiting goes on from when it began.

```elixir
{Cascode.Board.Keep, board: :context, url: "http://127.0.0.1:8120", key: key, into: "context", types: ["Question", "Answer"]}
```

It goes after the board and before a source that follows the same Graphboard, which then has `own: true`, so that the board knows its own words when they come back. Both use a
key that nobody else writes with. The Graphboard must know the kinds, and be one that gives a whole board (`GET /api/boards/NAME/json`). 5,000 new things took 2.4 seconds to write (2026-12-28).

**What was expected** is such a rule too, with time in it. The program writes on the board what it waits for before it acts; the rule wants that there is no answer
`for_ms` long, and tells `in_time` when it came before that:

```elixir
"answered" => %{
  "where" => [%{"as" => "question", "type" => "Question"},
              %{"as" => "answer", "of" => "question", "link" => "answers", "way" => "in", "none" => true}],
  "for_ms" => 86_400_000,
  "give" => %{"type" => "expectation.missed", "data" => %{"text" => "Nobody answered {question.name}"}},
  "in_time" => %{"type" => "expectation.met", "data" => %{"ms" => "{so.ms}"}}}
```

**A sense** (`Cascode.Sense`) tells one thing apart and writes what it noticed on the board: a label, how sure it is, and what told it. It is a loop whose answers are labels,
so a rule or a small trained model answers what it can, and a language model only the rest. A rule of the board wakes it, and another rule can want what it said, so a seldom
needed one costs nothing until something else was noticed:

```elixir
{Cascode.Board, name: :context, rules: rules,
 to: [{:mood, %{"exact" => %{"type" => "message.new"}}}, {:assistant, %{"exact" => %{"type" => "message.angry"}}}]},
{Cascode.Sense, name: :mood, board: :context, sense: "mood", labels: %{"angry" => "complains, or threatens to leave", "calm" => "anything else"},
 ledger_path: "var/mood.jsonl", tiers: [{Cascode.Tier.RuleMatch, rules: cheap}], model: [gateway: gateway, model: "local-llm/small", local: ["local-llm"]]}
```

`Cascode.Sense.correct(:mood, decision, "calm")` puts one right: the board has it at once, and the same text gets that label from then on without asking anybody.
`Cascode.Sense.record("var/mood.jsonl")` says how often each level told it, and how often it was right. A level that is often wrong, or a model that is asked often, is what to work on.
Give each of `:to` a filter (`Cascode.Event.Filter`) as here, or every event of the board goes to all of them.

**Attention on a board** (`attention: true`) says how strongly each thing is lit. A change lights a little, an actor lights more (`light/3`), a part goes along the links by
their `weight`, and it fades with time. `Cascode.Board.text(board, :lit, most: 3_000)` is then the context for a model: the strongest first, as much as fits. The arithmetic
is that of the picture of now, below, which lights what a Graphboard knows; this one lights what is on the board.

**The picture of now** (`Cascode.Now`) is the part of what is known that is active at this moment. A graph holds what is
known ([Graphboard](https://github.com/OpenReplicant/Graphboard) is one; another is a module with six functions,
`Cascode.Now.Graph`), Cascode holds what is happening, and only views and changes cross between them. What a message or an
event names is lit; a part of that goes to what it is linked to, shared among all of that, so a decision with three links
lights them and a project with three hundred lights none; an answer of the assistant's and a change in the graph count for
less; and everything fades, with each new event and slowly with time. The arithmetic is one small module
(`Cascode.Now.Activation`), its eight numbers options with a reason each, none of them fitted yet.

```elixir
{:ok, session} = Cascode.Session.start_link(loop: loop,
                   now: [url: "http://127.0.0.1:8120", key: fn -> File.read!("graph.key") end, open: ["projects"]])
{:ok, _} = Cascode.Session.say(session, "What did S-340 say about the picture of now?")
[%{name: "S-340", activation: 0.8} | _] = Cascode.Now.lit(Cascode.Session.now(session), 10)
```

System 2 gets text on the most active things after the message, where memory's goes, with its sources and without what the
conversation holds already: the start of the prompt stays the same, so the model server's cache is used again. Each
decision records what was active (`lit`), but it is no part of the input, so the exact cache still knows an input again.
All of the picture counts as private, except for the boards named in `open`; a task that is not private is told the names
and titles of things on those, and nothing else. Without an answer from the graph the loop goes on: it waits for a second or
two at most, logs that once, and looks again later. It is off unless `now` is given.

## In real time: a model that talks

A conversation by voice cannot wait. These parts work on a [llama.cpp](https://github.com/ggml-org/llama.cpp) server of your own, and each can be used without the others:

| Part | What it is for |
| --- | --- |
| `Cascode.Slot` | one line of work on the server, with a cache of its own. `how/1` asks the server for its model's template |
| `Cascode.Talk` | the talk as text, always put together alike, so that only the newest words are left to read |
| `Cascode.Card` | a JSON answer read while it is written: each value is acted on as soon as it is there |
| `Cascode.Job` | a skill as a small job in another slot, which gives way while the talk needs the model |
| `Cascode.Quiet` | whoever talks comes first: everything else that wants the model waits for a silence, one at a time |
| `Cascode.Between` | what the model thinks in that silence: questions as data, their answers as events, and a talk that is made shorter while nobody waits |

```elixir
{:ok, how} = Cascode.Slot.how(url)
slots = for id <- [0, 1], do: %Cascode.Slot{url: url, how: how, id: id}
talk = Cascode.Talk.new(how, "You are a friend of the person you talk to. Short sentences.")
questions = Application.app_dir(:cascode, "priv/between/questions.json")

{:ok, between} = Cascode.Between.start_link(slots: slots, talk: talk, questions: questions, to: [:assistant])

{slot, prompt} = Cascode.Between.begin(between, message)     # whatever was thought ends here
{:ok, reply, size} = Cascode.Slot.stream(slot, prompt, [], "", fn piece, all -> say(piece); all <> piece end)
:ok = Cascode.Between.turn(between, message, reply, size)    # and from here it may think
```

What it thought comes as events (`between.answer`, `between.do`, `between.note`, `between.shorter`) to the sessions in `:to`, where rules, skills or a person decide on them like on any other event.
[between.md](between.md) has a run, what it costs, and how to word a question; `examples/between.exs` is a talk in the terminal. With a voice, call `Cascode.Between.heard/1` at the first sound, and `nothing/1` if it was only a noise.

## Numbers that can be changed, and learned

Every agent has numbers in it that somebody guessed: how sure is sure enough, how long is a pause. `Cascode.Parameter` keeps each with its range and its meaning beside the code that uses it, and lets it be changed while the program runs:

```elixir
defmodule MyAgent.Pause do
  use Cascode.Parameter
  parameter :sure, 0.6, {0.0, 1.0}, "how sure it has to be that they are done before it answers"
  def over?(p), do: enough?(:sure, p)
end

:ok = Cascode.Parameter.set(MyAgent.Pause, :sure, 0.7)
Cascode.Parameter.all(:my_agent)                             # each with what it is now, for a page or a search
Cascode.Parameter.on_choice(&MyAgent.Record.keep/1)          # each choice that rested on one
```

`Cascode.Learn` says from what came of such choices whether another number would have done better. You give the price of being wrong; it wants a gain on examples that the number was not chosen on, larger than their scatter,
and afterwards says whether the change is kept or taken back. `Cascode.Expect` foresees what comes next by counting (which of a few values, how likely, foretold by what), and so knows how surprising a thing is.

Both take only what was counted, or what a person or a test said. The model's own word on how it did is not among it, and nothing changes a number unless your program calls `set/3`. Both are functions over plain values:
nothing runs by itself, and no level of the loop uses them yet.

## Trying things out, and learning what is good

For an agent that makes something and finds out what those it is for make of it (a melody, a layout, a route), four parts that work with each other or alone:

| Part | What it is |
| --- | --- |
| `Cascode.Chunk` | a piece of something that works, as plain data: code with `{parameters}`, each with a least, a most and a usual value, and a role that says what it can take the place of. A person, a search or a model writes one; `faults/2` says what is wrong with its form |
| `Cascode.Regression` | how much is it worth? Learned from few answers, and it knows how unsure it is, so `draw/2` tries now and then what might be good (Thompson sampling) |
| `Cascode.Dynamics` | what would become of it? The state that follows from a state and an action: a forward model, learned from what was tried |
| `Cascode.Rehearsal` | many ways to go on, the most promising of them tried where it costs nothing, and the best one taken by weighted reasons |

```elixir
{:ok, best, others} =
  Cascode.Rehearsal.best(ways,
    guess: &MyAgent.foresee/1,          # cheap: which are worth trying at all
    try: &MyAgent.render/1,             # {:ok, result}: each of the kept ones, side by side
    why: &MyAgent.reasons/2,            # %{taste: 0.4, risk: -0.1}
    weights: %{taste: 2.0, risk: 1.0},
    keep: 7
  )
```

`Dynamics.checked/1` says how much of what changed was foreseen before it was learned. Look at it before you rely on a guess. None of them calls a model.

## A quick mind and slower helpers

A loop that has to answer in time can have a slower one over it, and that one can give work away. Each is an [environment](environments.md) of its own:

- the fast loop decides by itself and waits for nobody. It posts what happens as events;
- a small local model gets these events, and acts on the fast loop through tools that your program gives it: an aim, the meaning of a word. The fast loop takes that as one reason among others;
- what is hard or long goes to a helper with `Cascode.Handoff`: its tool `hand_over` returns at once, and the report comes back as an event. While something is being done, the same thing is not given away again.
  `Handoff.overview/1` has a line for each task, for what you tell the model; with its other tool, `tasks`, it can open one and see how far the helper is.
  A helper that says it is done is not taken at its word: where a tool refused its last call, or your own `:check` says that something is missing, it is asked once more. `delegate`, by contrast, waits for the sub-agent.

Which model does what is in the files of the environments. Set `age_ms` for the events, so that a model that fell behind does not act on what is over.

## How long it took

`Cascode.Trace` sends [OpenTelemetry](https://opentelemetry.io) traces: each decision with its levels, runs, calls of a model (with the time to its first words) and tools, to a
Collector or to Morphogen. It is one more hook, and off unless given. Traces hold names, times and counts, never what was said; the ledger is what remembers.

```elixir
{Cascode.Trace, name: :traces, url: "http://127.0.0.1:4318"}     # before the session
{Cascode.Session, name: :assistant, loop: [hooks: [{:trace, :traces}]] ++ loop}
```

## Pages

The package in [`web/`](../web/README.md), `cascode_web`: the conversation as it happens, each run as a tree of its steps, and the
decisions, with a person's word on each. They mount in a Phoenix app or run alone.

## Where it is heading

[design-2026-12-20.md](design-2026-12-20.md): an agent in an environment. It is a design, not a description of what is built.
