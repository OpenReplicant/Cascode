# The words of the System 1 skill standard

For [skill-standard.md](skill-standard.md), version 0.2 (2026-12-25; drafted a day earlier). Each word is taken from a published standard, or marked as ours.

**What is implemented** is in the column "In 0.2", by the name it has in the files; [Cascode](../README.md) reads nothing else.

**A System 1 skill is a graph of steps.** A large model drafts it from SKILL.md, a person approves it, a program runs it, and each question in it is answered by
the cheapest thing that has been shown to answer it well.

How it was chosen: a word is here only if one of four real skills needs it. Three were converted on 2026-12-22 (`recall`, `upstream`, `research`: 73 steps). The
fourth is Morphogen's question flow (`morphogen/constrained.py`), by which a small model improves a program. The names were checked in the standards' own files. A fifth, `propose-change`, made from `upstream`, is the example that version 0.2 was built on.

## The flow: BPMN 2.0

| Word | For | In 0.2 | Needed by |
| --- | --- | --- | --- |
| `startEvent`, conditional | when the skill applies | `triggers.json` | all |
| `serviceTask` | something is done: a tool, a command | `serviceTask` | all |
| `userTask` | a person approves | `userTask`, yes or no only | research |
| `businessRuleTask` | a question is answered | `businessRuleTask`; `ask` in a tree | all |
| `exclusiveGateway`, `conditionExpression` | the next step depends on an answer | `next` by answer; `if` in a tree | all |
| `dataObject` | an answer or a result that later steps take | `output`, `input` | all |
| `callActivity` | another skill is used | not built | research |
| `multiInstanceLoopCharacteristics` | for each | not built | research |
| `standardLoopCharacteristics`, `loopMaximum` | again, at most so many times | `loopMaximum`, `used_up` | question flow |
| `messageEventDefinition` | wait for something outside, such as a merge | not built | upstream |
| `timerEventDefinition` | the time is over | not built | question flow |
| `errorEventDefinition` | a step failed | `error` | all |
| `escalationEventDefinition` | the tries are used up, or nobody is sure: ask someone stronger | `escalationEvent`, `not_sure`; `abstain` in a tree | all |
| `endEvent` | the work is done | `endEvent` | all |
| `implementation` | what carries a step out | the deployment's `:implementations` and `:tools` | all |

## What is looked at: SOSA (W3C)

Not in 0.2; see "Next" in the standard.

| Word | For | In 0.2 | Needed by |
| --- | --- | --- | --- |
| `Sensor` | what tells one small thing about what comes in, whoever answers it | not built | the player of unknown games |
| `Observation`, `hasSimpleResult`, `resultTime` | one answer of it, and when | not built; a decision's entry in the ledger is close | the same |
| `ObservableProperty` | what it tells of | not built | the same |

## The questions: DMN 1.3

| Word | For | In 0.2 | Needed by |
| --- | --- | --- | --- |
| `decision` | one question with a fixed list of answers | an entry of `decisions.json` | all |
| `question`, `allowedAnswers` | its words, and what may be said | the same | all |
| `informationRequirement` | what it is given | `input` | all |
| `decisionTable`, hit policy `FIRST` | plain conditions, where the first that holds answers | `rules` | upstream, research, question flow |

## Who answered, and how well

| Word | From | For | In 0.2 |
| --- | --- | --- | --- |
| `wasDerivedFrom` | PROV-O | which SKILL.md a file was made from | `derived_from` |
| `wasAssociatedWith`; `Person`, `SoftwareAgent` | PROV-O | who gave an answer or a label | `by`, `source` |
| `Dataset`, `Model` | ML Schema | the labelled examples, and what was made from them | `data/`, an implementation |
| `ModelEvaluation`, `EvaluationMeasure` | ML Schema | what was measured, and in what | the calibration |
| `type`, `enum`, `required` | JSON Schema | the shape of what goes in and out | field names only |
| abstain, defer, policy distillation | reinforcement learning ([glossary.md](https://github.com/OpenReplicant/Cascode/blob/archive/python-1/s1-specs/glossary.md)) | not answering; passing it up; a cheaper answer learned from a dearer one | the same |

## Ours

All but `stale` are names in the files of 0.2: not sure is `not_sure`.

| Word | Why no standard has it |
| --- | --- |
| `write` | a step whose result is open text or code. To BPMN it is any task; here it matters, since only a `decision` can be handed to something cheap |
| not sure | an answer beside the allowed ones, and where it leads. DMN expects that a decision is always made |
| `right_when` | how anyone could know afterwards that an answer was right. Without it there are no labels, and nothing to learn from |
| `undoable` | whether a step can be taken back. BPMN's compensation says how, and not that it is impossible |
| stale | the skill has changed since a file was made from it |

## What words cannot settle

These are rules, and each needs a test that any program which runs such skills must pass. They are the new part of the standard.

1. **Not sure.** Below its cut a score is no answer. The step escalates; no score reaches the graph.
2. **Stale.** What was made from another SKILL.md does not run.
3. **Taking over.** A cheaper implementation answers a question only after a trial on real, labelled cases that its maker never saw.
4. **Checked in use.** A share of the answers is judged again, chosen without looking at the score. An answer that slips is stopped.
5. **A person approves** each step that cannot be undone, and each question that guards one. Two conversions of `upstream` differed on just such a question.
6. **Private input** reaches only what may see it.
7. **Without System 1** the skill still works: SKILL.md is the source.

Rules 1, 2, 4 and 7 are in version 0.2, and rule 6 only for the checks in use. Of rule 5 the first half is: a process does not load unless a person's yes,
given to all that the step takes, comes right before what cannot be undone, whatever decided before it. Rule 3 is Morphogen's part.

## Left out, as none of the four needs it

Parallel gateways, compensation, signals, lanes and pools, choreography; DMN's other hit policies, its expression language FEEL (ours are the conditions of `triggers.json`) and
its `decisionMaker`, which means a role in an organisation; ML Schema's experiments and hyperparameters; a new ontology. The files stay JSON: these are words, and not BPMN's XML.

## To decide

- **Who approves the draft of a graph** when a skill comes from somebody else: its author, or whoever installs it?
- **What runs a process.** A program calls `Cascode.Process.run/3`; no level of the loop does.
- **What to build next.** The question flow runs often and its results are measured, so its questions get labels by themselves. The three others run too rarely for that.
