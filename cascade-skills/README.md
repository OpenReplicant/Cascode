# Cascade Skills

An [Agent Skill](https://agentskills.io) with a `cascade/` folder: cheaper ways of carrying it out, each tried before a language model is asked.
Until 2026-12-28 this was called the System 1 skill standard, and the folder `system1/`.

**Why "cascade".** As in a cascade of classifiers or of language models: the cheap step answers when it is sure, and only what it is not sure of
goes on to a dearer one. The word is also used for steps that each work on what the step before gave. The process inside a skill (`process.json`) is that;
the levels are so only in part today, as "Next: what a level hands on" in the standard says.

- [standard.md](standard.md): v0.2, which this library loads.
- [terms.md](terms.md): where its words come from: BPMN, DMN, PROV-O and ML Schema.

The design of the Python version (contracts, harness, modules, plan, methods, prior art), its results and how to reproduce them are at the tag
`archive/python-1`: [s1-specs](https://github.com/OpenReplicant/Cascode/tree/archive/python-1/s1-specs),
[results](https://github.com/OpenReplicant/Cascode/tree/archive/python-1/results), [REPRODUCE.md](https://github.com/OpenReplicant/Cascode/blob/archive/python-1/REPRODUCE.md).
