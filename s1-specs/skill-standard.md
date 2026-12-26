# The System 1 skill standard, v0.2

An ordinary Agent Skill plus an optional `system1/` folder that decides some of the skill's inputs without a model,
or carries the skill out step by step and asks a model only where one is needed.
An agent that knows nothing of System 1 uses the skill as before. "System 1" is the quick, cheap way of deciding;
"System 2" is a language model that reads the skill.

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
└── system1/                 optional
    ├── manifest.json        required: the hashes
    ├── triggers.json        required with a fast path: when the skill applies
    ├── fast_path.json       optional: rules or a tree that decide
    ├── decisions.json       required when the tree or the process asks: what is asked, and what may be said
    ├── process.json         optional: the skill as a flow of steps
    ├── data/<decision>.jsonl  optional: labelled examples to make an implementation from
    ├── evals/cases.jsonl    optional: inputs and what is expected of them
    ├── calibration.json     a deployment's own record, not hashed
    └── ledger.jsonl         a deployment's own record, not hashed
```

`test/fixtures/skills/order-desk` is a complete example of a tree, `test/fixtures/skills/propose-change` of a process.

Where the words come from is in [terms.md](terms.md).

## SKILL.md

It must pass `skills-ref validate` (PyPI `skills-ref` 0.1.1, command `agentskills validate`): its frontmatter has only
the Agent Skills fields, and `name` is the folder's name. Nothing in the frontmatter is needed for System 1.

## manifest.json

```json
{"spec": "0.2",
 "skill_md_sha256": "<SKILL.md, with LF line endings>",
 "files": {"fast_path.json": {"sha256": "<the file>", "derived_from": "<SKILL.md when the file was made>"}}}
```

It lists every file under `system1/` except itself, `calibration.json` and `ledger.jsonl`. `Cascode.Skill.pin/1`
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
