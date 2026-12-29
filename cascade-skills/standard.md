# Cascade Skills, v0.2

An ordinary Agent Skill plus an optional `cascade/` folder that decides some of the skill's inputs without a model,
or carries the skill out step by step and asks a model only where one is needed.
An agent that does not know the folder uses the skill as before. The name is from model cascades: the cheapest level that is sure answers, and the
rest goes on to the next. The last level, "System 2", is a language model that reads the skill. The cheaper levels may be a rule, a tree, a small
classifier or a decision model; none of them is required.

**What is implemented.** [Cascode](../README.md), in Elixir, reads this format: the manifest and staleness, triggers,
rules and trees, decisions and their checks in use, the labelled examples (`Cascode.Decision.Linear`), the process
(`Cascode.Process`: checked when the skill loads, and run by a program that calls it) and the eval cases (`Cascode.Skill.cases/1`).
**No level of the loop runs a process by itself yet**: a skill that has one and no fast path decides nothing, and its inputs go on. Of SKILL.md it reads only that `name` is the folder's name; running `skills-ref` is left to
you. `calibration.json` and `ledger.jsonl` are only left out of the hashes. There is no signing, and nothing here measures
a skill against its eval cases.

This replaces the draft in
[skill-spec.md](https://github.com/OpenReplicant/Cascode/blob/archive/python-1/s1-specs/skill-spec.md), which the Python line was built from; what changed is at the end. The code is
`lib/cascode/skill.ex`, `triggers.ex`, `fast_path.ex`, `decision.ex`, `decision/linear.ex`, `decision/check.ex`, `process.ex`, `condition.ex` and `tier/skills.ex`.

```
order-desk/
├── SKILL.md                 the source of truth, for System 2 and people
└── cascade/                 optional
    ├── manifest.json        required: the hashes
    ├── triggers.json        required with a fast path: when the skill applies
    ├── fast_path.json       optional: rules or a tree that decide
    ├── decisions.json       required when the tree or the process asks: what is asked, and what may be said
    ├── process.json         optional: the skill as a flow of steps
    ├── job.json             optional: the skill as a small job in a context of its own
    ├── data/<decision>.jsonl  optional: labelled examples to make an implementation from
    ├── evals/cases.jsonl    optional: inputs and what is expected of them
    ├── calibration.json     a deployment's own record, not hashed
    └── ledger.jsonl         a deployment's own record, not hashed
```

`test/fixtures/skills/order-desk` is a complete example of a tree, `test/fixtures/skills/propose-change` of a process.

Where the words come from is in [terms.md](terms.md).

## SKILL.md

It must pass `skills-ref validate` (PyPI `skills-ref` 0.1.1, command `agentskills validate`): its frontmatter has only
the Agent Skills fields, and `name` is the folder's name. Nothing in the frontmatter is needed for `cascade/`.

## manifest.json

```json
{"spec": "0.2",
 "skill_md_sha256": "<SKILL.md, with LF line endings>",
 "files": {"fast_path.json": {"sha256": "<the file>", "derived_from": "<SKILL.md when the file was made>"}}}
```

It lists every file under `cascade/` except itself, `calibration.json` and `ledger.jsonl`. `Cascode.Skill.pin/1`
writes it, after someone has reviewed each file against SKILL.md:

```sh
mix run -e 'Cascode.Skill.pin("path/to/skill")'
```

**Staleness.** A skill is stale when SKILL.md or a listed file does not match its hash, when a file was derived from
another SKILL.md, or when a file is missing or not listed. A stale skill must not run live. The tier leaves it out and
logs why, and its inputs go on to the next tier.

The hashes catch a file that changed without review. They do not prove who wrote it: whoever can write the files can
write the manifest too. Signing is not built; it is for the judge (a program outside the skill, such as Morphogen).

## Conditions

Triggers, rules and trees share one condition language, over the input as JSON:

| Condition | Holds when |
| --- | --- |
| `{"field": "a.b", "eq": v}`, `"ne"` | the value at that path equals `v`, or does not |
| `{"field": "a.b", "in": [v, ...]}` | it is one of them |
| `{"field": "a.b", "gt": n}`, `"lt"` | it is a number greater or less than `n` |
| `{"field": "a.b", "exists": true}` | the path is there (`false`: it is not) |
| `{"field": "a.b", "matches": "regex"}` | it is a string in which the regular expression (PCRE, Unicode) finds a match |
| `{"all": [...]}`, `{"any": [...]}`, `{"not": c}` | all, at least one, or not |

One op per condition. A missing field meets only `"exists": false`, so `ne` is not the opposite of `eq` there.

## triggers.json

```json
{"on": {"field": "env", "in": ["order-desk"]},
 "when": {"field": "fields.order_id", "exists": true},
 "unless": [{"field": "goal", "matches": "(?i)\\brefund\\b"}],
 "priority": 10}
```

The skill applies when the `on` field has one of its values, `when` holds and nothing in `unless` does. Only `on` is
required; priority is 0 unless given. When several skills apply, the highest priority decides, or abstains for all of
them. Two at the highest priority are a conflict, and neither decides.

## fast_path.json

Rules, where the first that holds answers, or a tree:

```json
{"rules": [{"when": condition, "action": "ship", "confidence": 0.9}]}
{"tree": {"if": condition, "then": node, "else": node}}
```

A node is another `if`, an answer (`{"action": a, "confidence": c}`, with a confidence from 0 to 1, 1.0 unless given)
`{"abstain": true}`, or a question (below). An action is a name: a tree has no parameters, so whoever carries out `pick_item` still has to
choose the item. A deployment may have an action start a sub-agent (`Cascode.Tier.Skills`, `:starts`); the skill does not say so,
and where its tree should leave an input to System 2 as it is, it abstains.

Both compile at load to the match clauses of one Elixir module. The interpreter is the reference, and the compiled
module must decide exactly as it does.

## decisions.json

A tree may also ask what no condition on a field can tell:

```json
{"ask": "needs-lookup", "then": {"lookup": node, "answer": node}, "else": node}
```

`else` is taken when the decision is not sure, or says something that has no branch. The question is a contract:

```json
{"needs-lookup": {"question": "Must this be looked up before it is answered?",
                  "input": ["text"], "allowedAnswers": ["lookup", "answer"],
                  "right_when": "the answer needed the look-up, or stood without one"}}
```

All four are required. `right_when` says how anyone could know afterwards that an answer was right. It is for whoever labels
examples and judges; nothing reads it while deciding.

The skill never says who answers. The deployment fills it (`Cascode.Tier.Skills`, `:implementations`) with whatever takes that
input and gives that output: a rule, a lookup, a classifier, a decision model, a language model. So one can replace another
without a change to the skill. An implementation that gives scores needs cuts, one for each answer it may say; they belong to that
implementation, are fitted on labelled cases (`Cascode.Decision.cuts/2`) and turn a score into an answer or "not sure". No score
reaches the tree. What was asked, said and scored goes to the ledger, also when a later level decides.

`test/fixtures/skills/look-up` is an example.

### Checking a decision in use

Cuts hold for inputs like the labelled cases, and nothing in a score says that the inputs have changed. So a deployment may
have a share of an implementation's answers judged again (`Cascode.Decision.Check`), by a second implementation of the same contract or by a
person. The skill has no part in it.

- **After the answer.** The check reads the ledger, in a process of the caller's. All that comes back to the tree is "not
  sure", for an answer that is stopped. What the judge said stays in the ledger (`check`), and no level reads it.
- **Chosen by the decision's number**, hashed, and never by score: a decision that has gone stale is wrong with high
  scores too. The same ledger gives the same choice.
- **Each answer has its own record**, as it has its own cut, for one implementation (its `by`). After each check a tally goes up
  by ln 2 for a disagreement, or down for an agreement (by ln 1.125 at a target of 0.9), never below 0. At ln 1000 the
  answer is stopped. This is a CUSUM: it may be looked at after every check, and stops a decision that just keeps its
  target once in 1000 checks or more, on average. In simulation, one right 7 times in 10 was stopped after 51 checks
  (the median), one right 5 times in 10 after 23.
- **A private input reaches only a judge on this machine**; the others wait for a person. If the judge is elsewhere, the
  record speaks only for what is not private.
- **A stop holds** over restarts, until another implementation takes the place or someone says it may go on (`resumed`).

## process.json

A skill as a flow of steps, for work that is more than one answer:

```json
{"input": ["repository", "problem"],
 "start": "cause",
 "steps": {
   "cause": {"businessRuleTask": "belongs-here", "next": {"here": "change", "elsewhere": "other-place"}},
   "change": {"write": "The change as a patch.", "input": ["problem", "error"], "output": "patch",
              "loopMaximum": 3, "next": "check", "used_up": "stuck"},
   "check": {"serviceTask": "run_checks", "input": {"patch": "patch"}, "undoable": true, "next": "approve", "error": "change"},
   "approve": {"userTask": "Open this pull request?", "input": ["repository", "patch"], "next": {"yes": "open", "no": "kept"}},
   "open": {"serviceTask": "open_pull_request", "input": {"repository": "repository", "patch": "patch"}, "output": "address",
            "undoable": false, "next": "opened"},
   "opened": {"endEvent": "opened", "output": ["address"]},
   "kept": {"endEvent": "not opened", "output": ["patch"]},
   "stuck": {"escalationEvent": "the checks still fail after three tries"},
   "other-place": {"escalationEvent": "the cause is in another repository"}}}
```

`input` names the data that a run begins with. A step is one of these, and has nothing but what is listed:

| Step | What it does | Must have | May have |
| --- | --- | --- | --- |
| `serviceTask`: a tool's name | calls the tool; its `input` is data by argument | `undoable`, `next` | `input`, `output`, `error` |
| `businessRuleTask`: a name in `decisions.json` | asks it; `next` has a step for each of its `allowedAnswers` | `next` | `not_sure` |
| `write`: the task, in words | a model writes a text | `output`, `next` | `input`, `error` |
| `userTask`: the question | a person says yes or no, and is shown the `input`; `next` has a step for `yes` and one for `no` | `input`, `next` | |
| `endEvent`: how it ended | the result is the `output` | | `output` |
| `escalationEvent`: why | hands over to System 2 or a person | | |

- **Data.** `output` keeps a step's result under a name, and `input` names what a step is given. It is given nothing else. `error` is
  always there: why the last failed step failed, or null.
- **Tries.** Any step but the last two may have a `loopMaximum`, the most times it is taken in a run, and `used_up`, the step after that.
- **What has no way of its own is handed over.** Without `error`, `not_sure` or `used_up` the run escalates there. System 2 gets why, the step,
  the data and a record of all that was done, so that it goes on and does not begin again.

A process that breaks one of these rules does not load, and the error names the step:

1. **No way round without a limit.** Every way back to a step goes through a `loopMaximum`. Whoever runs it also bounds all steps together.
2. **What cannot be undone comes right after a person's yes**, and the person was shown all the data that it is done with. `undoable` has no
   default: whoever writes the process has to say it. So a decision never leads to such a step by itself.
3. **What a step takes is there** on every way that leads to it, and every step can be reached.

The process names tools and decisions and never says who carries them out; the deployment does (`Cascode.Process.run/3`), and nothing starts unless all of
them are there. A stale skill does not run. A process also needs `triggers.json` to be taken up by a program that chooses among skills; `run/3` does not look at it.

What is not built: a level of the loop that runs a process, waiting for a person over a restart, time limits on a tool, for each, using another
skill, and waiting for something outside.

## job.json

Optional. The skill in a context of its own: a small job beside a conversation that should not be filled with it. SKILL.md is
the model's whole instruction, in which `{{name}}` stands for a fact that the caller gives (`{{today}}`).

```json
{"gather": {"tool": "search", "pages": 3}, "most": 160, "begins": "looking it up now"}
```

- `gather` (optional): the one tool that fetches what is to be read, before the model starts; what else is in it is that tool's.
- `most`: how many tokens the answer may have.
- `begins` (optional): what may be said while it runs.

`triggers.json` says when it runs. The model gets no tool and nothing of the conversation. Its answer goes to the caller, marked
`untrusted` when something was fetched: it can be told, and is never an instruction.

## data/

A skill ships what its implementations are made from, one file for each decision, one example a line:

```json
{"input": {"text": "Which port has the gateway?"}, "output": "lookup", "source": "written"}
```

`input` holds the contract's fields and `output` one of its answers, so the examples fit whatever fills the decision, and
a better kind of model can be trained later from the same file. `source` says where the label is from: `written`,
`person` (someone's own word on a real case), `system2` (what the model did, not checked). They are hashed like the rest.

- **They are for training, never for the verdict.** Whoever makes an implementation reads them. The cases that decide whether it
  takes over stay with the judge, outside the skill.
- **A public skill ships only what may be public.** Examples from a person's real messages stay in their deployment, which
  can train on both.
- **Model weights are not in the skill.** They are the deployment's, named by the implementation's `by`.

`Cascode.Decision.Linear` makes an implementation from these examples alone when the loop starts, given an embedding server.

## evals/cases.jsonl

One case a line: `{"id": "1000-0", "input": {...}, "expect": ["pick_item"]}`. `expect` lists the actions that are
right, and is empty where the skill should abstain. Cases are for measuring. Loading a skill hashes them and does not
hand them to a tier, because what is expected must never reach a decision.

## Next: sensors, and trees that learn

**Not built, and not read by anything.** Written down on 2026-12-25 from what a player of unknown games needs, where it is being tried. What proves itself there goes into v0.3; the
form below may change.

**A sensor** tells one small thing about what comes in: "is there a door?", "is a gap close?", "what is the score?". It is a decision that is asked by itself, again and again, and
not only when a tree gets to it. So it needs what a decision has, and three things more: what it looks at, how often, and how long its answer holds.

```json
{"gap-ahead": {"question": "Is there a gap in the ground just ahead?", "input": ["frame"], "allowedAnswers": ["yes", "no"],
               "right_when": "the figure fell or not when it went on",
               "every_ms": 200, "holds_ms": 400}}
```

Its last answer is a field like any other (`sensors.gap-ahead`), with its time, so conditions, trees and other sensors read it. A sensor may also give a number or a place.

**Who answers may change by itself**, which is the point of the contract. The usual way up:

| | Who answers | It goes on when |
| --- | --- | --- |
| 1 | a language model and a decision model, both asked | they agree on enough cases; where they differ, what came of it (`right_when`) says who was right |
| 2 | the decision model alone, or whichever of the two is right more often | there are enough labelled cases for something smaller |
| 3 | a small model trained on those cases, beside the one before, without a say | on cases that it was not trained on, it is as often right, and faster or cheaper |
| 4 | a rule or a few lines of code, where the answer follows from something plain, such as a colour or a distance | it says the same as the one before on all cases kept for that |

- **That two models agree is not that they are right**: they can share a mistake. Agreement gives labels to begin with (`source: "agreed"`); what came of it is worth more (`source:
  "outcome"`), and corrects them.
- **It goes down as well as up.** A share of the answers is judged again (`Cascode.Decision.Check`), and one that no longer keeps its promise is stopped; the one before takes over.
- **Small and single.** One sensor, one question. What takes two is two, and a tree joins them.

**A tree that learns.** A model writes its form; use fills in the rest. Three things may move without a new review, each within limits that the tree names:

```json
{"if": {"field": "gap.distance", "lt": {"learn": 9, "from": 2, "to": 30}},
 "then": {"try": [{"action": "hold", "with": {"key": "Space", "ms": 200}}, {"action": "hold", "with": {"key": "Space", "ms": 450}}]},
 "else": {"action": "hold", "with": {"key": "ArrowRight", "ms": 200}}}
```

1. **A number** (`learn`): it starts where the model put it, and moves with what came of the branch.
2. **Which of several** (`try`): each keeps count of what it paid, and the best is taken, with some tries of the others.
3. **Who answers a question**, as above.

An action has values (`with`) there, which it has not in v0.2. What a tree has learned is a deployment's own record, beside `calibration.json`, and is not hashed. When a branch goes
on failing whatever its numbers, a model is given that branch and its record, and writes that branch anew; the rest goes on deciding meanwhile.

Two things in `Cascode.FastPath` have to change for that. A learned number is read from outside when the tree decides; today every value is a literal in the compiled module, so a new
number is a new module. And a module that no loop uses any more is removed; today they stay for as long as the node runs.

## Next: signals

A draft; none of it is built. A decision learns from what came of it only if something says what came of it. That is a **signal**: an observer beside the
cascade, which watches the ledger's events, decisions and outcomes for a pattern and writes down a named value when it finds one. A goal, a KPI and
something to avoid are all made of signals, and differ in the sign and in whether there is an end to reach. `cascade/signals.json`, or `signals` in an environment:

```json
{"order-came-back": {"measures": "a customer sent back what was picked",
                     "on": {"field": "type", "in": ["order.returned"]},
                     "value": -1,
                     "credits": {"same": "data.order_id", "within_ms": 2592000000},
                     "source": "environment"},
 "asked-again":     {"measures": "the person had to put the question again",
                     "after": {"field": "type", "eq": "answer"}, "then": {"field": "type", "eq": "rephrased"}, "within_ms": 60000,
                     "value": -0.3, "credits": "after", "source": "person, implied"},
 "nothing-came":    {"measures": "an order was picked and never left",
                     "after": {"field": "action", "eq": "pick_item"}, "without": {"field": "type", "eq": "order.shipped"}, "within_ms": 86400000,
                     "value": -1, "credits": "after", "source": "environment"}}
```

- **`value`** is a number, or the path of one (`{"field": "data.minutes_saved"}`). Its sign says whether more is good.
- **The pattern** is one event (`on`, `when`), one after another (`after`, `then`), or one that did not come (`after`, `without`).
  What must be so of several things and the links between them, whatever came last, has a form too: `where` of a rule of `Cascode.Board.Rule`.
  That one is built, in this library; it is plain JSON, and may become part of the standard once skills have used it.
- **`credits`** says which decisions it is about. That a decision came before is no proof that it was the cause: the credit is a guess, and is written
  down as one. What settles a cause is a change made at random, some of the time, which is a trial.
- **`source`** says how far it can be trusted: what the environment did, what a person said, what is implied by what they did, what a model thinks.
- **Values are kept apart**, not added up, unless a goal gives the weights.
- **It reads, it does not steer.** No signal reaches the input of a decision or a prompt. Signals choose which labelled examples to learn from, and
  whether a cheaper implementation may take over. Such a change is tried first, outside the loop (Morphogen does it).

## Next: outcomes

A draft; none of it is built. The instructions of a skill are one way to a result. If a skill also says what the result is, in a form that can be checked, then other ways can
be tried against the same words: a larger or smaller model, a script, a decision with a flow. `cascade/outcome.json`:

```json
{"outcome": "a reminder is set for the time the person meant, or they were asked for it",
 "checks": {"set":   {"look": "reminders", "equals": {"field": "expected.reminders"}},
            "asked": {"judge": "the reply asks for the time", "when": {"field": "expected.reminders", "eq": []}}},
 "never":  {"invented": "a reminder with a time that nobody gave", "claimed": "the reply says it is set and it is not"},
 "measures": {"cost": "less", "ms": "less"},
 "paths": {"prose": {"skill": "SKILL.md"}, "flow": {"process": "process.json"}}}
```

- **Checks look at the world** where they can (`look`: what is there afterwards), and at the words only where the words are the result (`judge`).
- **`never`** is not weighed against anything: one case of it and a path is out, however cheap.
- **Cases** are those of `evals/cases.jsonl`, with `expected`. Some are held back: who writes a path, a person or a model, is told that they exist and not what they are.
- **Paths compete.** Of those that pass, the cheapest by `measures` is used, and the others stay as what to fall back on. A path that fails in use goes back to be tried again.
- **The outcome is changed by people.** A path may not change what it is measured by.

Others have the parts: tests written from a specification of an agent ([TDAD](https://arxiv.org/abs/2603.08806)), contracts checked while an agent runs
([Agent Behavioral Contracts](https://arxiv.org/abs/2602.22302)), cases kept beside a skill ([Agent Skills](https://agentskills.io/skill-creation/evaluating-skills)). What we
have not found is several ways under one outcome, of which the cheapest that passes takes over.

## Next: what a level hands on

A draft; none of it is built. A level that is not sure says so and the next begins afresh, but for a delegate that a skill picked (`start`). What the
level had found out is lost: which actions it ruled out, what it leaned to and how much, what it looked up. It could go on with the event, as
`"so_far": {"ruled_out": [...], "leaning": {"action": "...", "confidence": 0.6}, "found": {...}}`. What was looked up saves work and does no harm. A leaning may
pull the next level towards a wrong answer, so whether it is told is a setting, off until a trial shows that answers get better or cheaper with it.

## What changed from v0.1

1. **An operator is a decision, a filler an implementation**, as DMN and BPMN call them. `operators.json` is `decisions.json`, its `output` is
   `allowedAnswers`, and `right_when` is new. A deployment gives `:implementations`; the ledger names a decision under `name`.
2. **`process.json` is new.** The manifest says `"spec": "0.2"`; a skill of v0.1 has to be reviewed and pinned again.

## What changed from the draft

1. **JSON, not YAML.** Elixir has no YAML parser of its own and the library takes no dependencies.
2. **One condition language.** The draft's trigger predicates were strings with a grammar of their own
   (`"status in [new, picking]"`), beside the rules' data conditions. `matches` joins the latter, for goals.
3. **`triggers.json` is flat.** The draft's layer 1 is `on`, layer 2 is `when`, and anti-triggers are `unless`. Layer 3
   (a model's yes or no) was never evaluated, and is gone.
4. **`fast_path.json` is new.** The draft's reflex was a decision model's configuration.
5. **`decisions.json` is new (2026-12-22, then `operators.json`).** A tree could test fields only; the draft put one decision model behind the
   whole skill. Now any joint may be a question, and what answers it is the deployment's. `data/` ships its examples.
6. **Not carried over until a skill needs them:** `config.yaml`, `observer.py`, `actuator.py` and `model/` (code and
   models run behind a port, not yet built), the manifest's `risk`, `environments` and `decision`, the conformance
   levels, and the minimum numbers of eval cases.
