# The words of the System 1 skill standard (draft, 2026-12-24)

For version 0.2 of [skill-standard.md](skill-standard.md). Each word is taken from a published standard, or marked as ours.

**What is implemented: version 0.1 only, under its own names.** Nothing here has been renamed or added in the code. The
"Now called" column also has names from trial conversions of skills (such as `do`, `gives`, `limit`, `on_fail`) that
[Cascode](../README.md) does not read.

**A System 1 skill is a graph of steps.** A large model drafts it from SKILL.md, a person approves it, a program runs it, and each question in it is answered by
the cheapest thing that has been shown to answer it well.

How it was chosen: a word is here only if one of four real skills needs it. Three were converted on 2026-12-22 (`recall`, `upstream`, `research`: 73 steps). The
fourth is Morphogen's question flow (`morphogen/constrained.py`), by which a small model improves a program. The names were checked in the standards' own files.

## The flow: BPMN 2.0

| Word | For | Now called | Needed by |
| --- | --- | --- | --- |
| `startEvent`, conditional | when the skill applies | `triggers.json` | all |
| `serviceTask` | something is done: a tool, a command | `do` | all |
| `userTask` | a person answers or approves | `do` | research |
| `businessRuleTask` | a question is answered | `ask`, `decide` | all |
| `exclusiveGateway`, `conditionExpression` | the next step depends on an answer | `if`, `next` | all |
| `dataObject` | an answer or a result that later steps take | `gives`, `takes` | all |
| `callActivity` | another skill is used | missing | research |
| `multiInstanceLoopCharacteristics` | for each | missing | research |
| `standardLoopCharacteristics`, `loopMaximum` | again, at most so many times | `limit` | question flow |
| `messageEventDefinition` | wait for something outside, such as a merge | missing | upstream |
| `timerEventDefinition` | the time is over | missing | question flow |
| `errorEventDefinition` | a step failed | `on_fail` | all |
| `escalationEventDefinition` | the tries are used up, or nobody is sure: ask someone stronger | `abstain`, `llm` | all |
| `implementation` | what carries a step out | `filler` | all |

## The questions: DMN 1.3

| Word | For | Now called | Needed by |
| --- | --- | --- | --- |
| `decision` | one question with a fixed list of answers | operator | all |
| `question`, `allowedAnswers` | its words, and what may be said | `question`, `output` | all |
| `informationRequirement` | what it is given | `input` | all |
| `decisionTable`, hit policy `FIRST` | plain conditions, where the first that holds answers | `rules` | upstream, research, question flow |

## Who answered, and how well

| Word | From | For | Now called |
| --- | --- | --- | --- |
| `wasDerivedFrom` | PROV-O | which SKILL.md a file was made from | `derived_from` |
| `wasAssociatedWith`; `Person`, `SoftwareAgent` | PROV-O | who gave an answer or a label | `by`, `source` |
| `Dataset`, `Model` | ML Schema | the labelled examples, and what was made from them | `data/`, a filler |
| `ModelEvaluation`, `EvaluationMeasure` | ML Schema | what was measured, and in what | the calibration |
| `type`, `enum`, `required` | JSON Schema | the shape of what goes in and out | field names only |
| abstain, defer, policy distillation | reinforcement learning ([glossary.md](https://github.com/OpenReplicant/Cascode/blob/archive/python-1/s1-specs/glossary.md)) | not answering; passing it up; a cheaper answer learned from a dearer one | the same |

## Ours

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

Rules 1, 2, 4 and 7 are in version 0.1, and rule 6 only for the checks in use. Rule 3 is Morphogen's part, and rule 5 is new.

## Left out, as none of the four needs it

Parallel gateways, compensation, signals, lanes and pools, choreography; DMN's other hit policies, its expression language FEEL (ours are the conditions of version 0.1) and
its `decisionMaker`, which means a role in an organisation; ML Schema's experiments and hyperparameters; a new ontology. The files stay JSON: these are words, and not BPMN's XML.

## To decide

- **Two renames:** operator becomes `decision`, and filler becomes `implementation`.
- **Who approves the draft of a graph** when a skill comes from somebody else: its author, or whoever installs it?
- **What to build first.** The question flow runs often and its results are measured, so its questions get labels by themselves. The three others run too rarely for that.
