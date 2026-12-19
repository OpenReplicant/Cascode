# The System 1 skill standard, v0.1

An ordinary Agent Skill plus an optional `system1/` folder that decides some of the skill's inputs without a model.
An agent that knows nothing of System 1 uses the skill as before. This replaces the draft in
[skill-spec.md](skill-spec.md), which the Python line was built from; what changed is at the end. The code is
`lib/cascode/skill.ex`, `triggers.ex`, `fast_path.ex`, `condition.ex` and `tier/skills.ex`.

```
order-desk/
├── SKILL.md                 the source of truth, for System 2 and people
└── system1/                 optional
    ├── manifest.json        required: the hashes
    ├── triggers.json        required with a fast path: when the skill applies
    ├── fast_path.json       optional: rules or a tree that decide
    ├── evals/cases.jsonl    optional: inputs and what is expected of them
    ├── calibration.json     a deployment's own record, not hashed
    └── ledger.jsonl         a deployment's own record, not hashed
```

`test/fixtures/skills/order-desk` is a complete example.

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
write the manifest too. Signing is the judge's (build step 9).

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
or `{"abstain": true}`. An action is a name: v0.1 has no parameters, so whoever carries out `pick_item` still has to
choose the item.

Both compile at load to the match clauses of one Elixir module. The interpreter is the reference, and the compiled
module must decide exactly as it does.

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
5. **Not carried over until a skill needs them:** `config.yaml`, `observer.py`, `actuator.py` and `model/` (code and
   models run behind a port, later in the plan), the manifest's `risk`, `environments` and `decision`, the conformance
   levels, and the minimum numbers of eval cases.
