# The System 1 skill standard, v0.1

An ordinary Agent Skill plus an optional `system1/` folder that decides some of the skill's inputs without a model.
An agent that knows nothing of System 1 uses the skill as before. "System 1" is the quick, cheap way of deciding;
"System 2" is a language model that reads the skill.

**What is implemented.** [Cascode](../README.md), in Elixir, reads this format: the manifest and staleness, triggers,
rules and trees, operators and their checks in use, the labelled examples (`Cascode.Operator.Linear`) and the eval cases
(`Cascode.Skill.cases/1`). Of SKILL.md it reads only that `name` is the folder's name; running `skills-ref` is left to
you. `calibration.json` and `ledger.jsonl` are only left out of the hashes. There is no signing, and nothing here measures
a skill against its eval cases.

This replaces the draft in
[skill-spec.md](https://github.com/OpenReplicant/Cascode/blob/archive/python-1/s1-specs/skill-spec.md), which the Python line was built from; what changed is at the end. The code is
`lib/cascode/skill.ex`, `triggers.ex`, `fast_path.ex`, `operator.ex`, `operator/linear.ex`, `operator/check.ex`, `condition.ex` and `tier/skills.ex`.

```
order-desk/
├── SKILL.md                 the source of truth, for System 2 and people
└── system1/                 optional
    ├── manifest.json        required: the hashes
    ├── triggers.json        required with a fast path: when the skill applies
    ├── fast_path.json       optional: rules or a tree that decide
    ├── operators.json       required when the tree asks: what is asked, and what may be said
    ├── data/<operator>.jsonl  optional: labelled examples to make a filler from
    ├── evals/cases.jsonl    optional: inputs and what is expected of them
    ├── calibration.json     a deployment's own record, not hashed
    └── ledger.jsonl         a deployment's own record, not hashed
```

`test/fixtures/skills/order-desk` is a complete example.

Where the words of version 0.2 are to come from is in [terms.md](terms.md), a draft.

## SKILL.md

It must pass `skills-ref validate` (PyPI `skills-ref` 0.1.1, command `agentskills validate`): its frontmatter has only
the Agent Skills fields, and `name` is the folder's name. Nothing in the frontmatter is needed for System 1.

## manifest.json

```json
{"spec": "0.1",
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
`{"abstain": true}`, or a question (below). An action is a name: v0.1 has no parameters, so whoever carries out `pick_item` still has to
choose the item. A deployment may have an action start a sub-agent (`Cascode.Tier.Skills`, `:starts`); the skill does not say so,
and where its tree should leave an input to System 2 as it is, it abstains.

Both compile at load to the match clauses of one Elixir module. The interpreter is the reference, and the compiled
module must decide exactly as it does.

## operators.json

A tree may also ask what no condition on a field can tell:

```json
{"ask": "needs-lookup", "then": {"lookup": node, "answer": node}, "else": node}
```

`else` is taken when the operator is not sure, or says something that has no branch. The question is a contract:

```json
{"needs-lookup": {"question": "Must this be looked up before it is answered?",
                  "input": ["text"], "output": ["lookup", "answer"]}}
```

The skill never says who answers. The deployment fills it (`Cascode.Tier.Skills`, `:operators`) with whatever takes that
input and gives that output: a rule, a lookup, a classifier, a decision model, a language model. So one can replace another
without a change to the skill. A filler that gives scores needs cuts, one for each output it may say; they belong to that
filler, are fitted on labelled cases (`Cascode.Operator.cuts/2`) and turn a score into an answer or "not sure". No score
reaches the tree. What was asked, said and scored goes to the ledger, also when a later level decides.

`test/fixtures/skills/look-up` is an example.

### Checking an operator in use

Cuts hold for inputs like the labelled cases, and nothing in a score says that the inputs have changed. So a deployment may
have a share of a filler's answers judged again (`Cascode.Operator.Check`), by a second filler of the same contract or by a
person. The skill has no part in it.

- **After the answer.** The check reads the ledger, in a process of the caller's. All that comes back to the tree is "not
  sure", for an output that is stopped. What the judge said stays in the ledger (`check`), and no level reads it.
- **Chosen by the decision's number**, hashed, and never by score: an operator that has gone stale is wrong with high
  scores too. The same ledger gives the same choice.
- **Each output has its own record**, as it has its own cut, for one filler (its `by`). After each check a tally goes up
  by ln 2 for a disagreement, or down for an agreement (by ln 1.125 at a target of 0.9), never below 0. At ln 1000 the
  output is stopped. This is a CUSUM: it may be looked at after every check, and stops an operator that just keeps its
  target once in 1000 checks or more, on average. In simulation, one right 7 times in 10 was stopped after 51 checks
  (the median), one right 5 times in 10 after 23.
- **A private input reaches only a judge on this machine**; the others wait for a person. If the judge is elsewhere, the
  record speaks only for what is not private.
- **A stop holds** over restarts, until another filler takes the place or someone says it may go on (`resumed`).

## data/

A skill ships what its fillers are made from, one file for each operator, one example a line:

```json
{"input": {"text": "Which port has the gateway?"}, "output": "lookup", "source": "written"}
```

`input` holds the contract's fields and `output` one of its answers, so the examples fit whatever fills the operator, and
a better kind of model can be trained later from the same file. `source` says where the label is from: `written`,
`person` (someone's own word on a real case), `system2` (what the model did, not checked). They are hashed like the rest.

- **They are for training, never for the verdict.** Whoever makes a filler reads them. The cases that decide whether it
  takes over stay with the judge, outside the skill.
- **A public skill ships only what may be public.** Examples from a person's real messages stay in their deployment, which
  can train on both.
- **Model weights are not in the skill.** They are the deployment's, named by the filler's `by`.

`Cascode.Operator.Linear` makes a filler from these examples alone when the loop starts, given an embedding server.

## evals/cases.jsonl

One case a line: `{"id": "1000-0", "input": {...}, "expect": ["pick_item"]}`. `expect` lists the actions that are
right, and is empty where the skill should abstain. Cases are for measuring. Loading a skill hashes them and does not
hand them to a tier, because what is expected must never reach a decision.

## What changed from the draft

1. **JSON, not YAML.** Elixir has no YAML parser of its own and the library takes no dependencies.
2. **One condition language.** The draft's trigger predicates were strings with a grammar of their own
   (`"status in [new, picking]"`), beside the rules' data conditions. `matches` joins the latter, for goals.
3. **`triggers.json` is flat.** The draft's layer 1 is `on`, layer 2 is `when`, and anti-triggers are `unless`. Layer 3
   (a model's yes or no) was never evaluated, and is gone.
4. **`fast_path.json` is new.** The draft's reflex was a decision model's configuration.
5. **`operators.json` is new (2026-12-22).** A tree could test fields only; the draft put one decision model behind the
   whole skill. Now any joint may be a question, and what answers it is the deployment's. `data/` ships its examples.
6. **Not carried over until a skill needs them:** `config.yaml`, `observer.py`, `actuator.py` and `model/` (code and
   models run behind a port, not yet built), the manifest's `risk`, `environments` and `decision`, the conformance
   levels, and the minimum numbers of eval cases.
