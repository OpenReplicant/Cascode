# Proposals to the system1-skills standard (from the harness, 2026-12-07)

Written here, not in `../system1-skills`, because that repository had uncommitted work in progress when this was
written. For its owner to accept, change or reject. Each comes from running standard skills in this harness
(`cascode/skill/standard.py`, `tests/test_standard.py`).

**What was done.** The standard v0 layout (`SKILL.md` + `system1.yaml`) is now the harness's only skill format;
its own older layout is gone. The order desk, BabyAI and doclabel skills, converted, ran step for step exactly as
the originals (actions, parameters, gate verdicts, states) before the old layout was removed. The standard's
`python -m system1 conform` puts each at L0.

## 1. A harness-backed observer cannot reach L1

The harness answers the `next-action` question; the reference runner has no `.py` adapter for it, so it proposes
nothing (standard section 4). L1 needs a vector expecting each policy, which that runner will never produce.
**Proposal:** let a vector name the backend it is for (`"backend": "cascode"`), and let `conform` count a policy as
covered by a vector for another backend, reported as such. Or define L1 per backend.

## 2. Risk names

The standard's effects use `read`, `write`, `external`, `irreversible`; the harness uses `read`, `write`,
`destructive`. The harness maps `irreversible` to `destructive`, and `external` to `write`. **Proposal:** adopt
`irreversible` for the harness's top level (no change to the standard), and say what `external` means for gating:
is a call that leaves the system but can be undone a `write`?

## 3. Risk should do something

In the standard, `risk` is a note. In the harness, each risk level has its own gate threshold, and a policy's risk
is the highest of its effects (composition never lowers it). **Proposal:** a `gate` block keyed by risk level,
`{read: 0.5, write: 0.7, irreversible: 0.9}`, read by any runner that has a confidence, with hosts allowed to raise
it, never lower it.

## 4. Calibration and its binding

Measured: on the tutorial task, an uncalibrated System 1 routed 7 of 200 tickets wrong; calibrated, none
(`docs/tutorial.md`). The calibration record is only valid for the model, observer, config and SKILL.md it was
fitted on. **Proposal:** adopt `schemas/calibration.schema.json` (already proposed in standard section 5) and a
manifest field pointing to it. Converting a skill's layout changes its config hash, so it needs recalibrating.
That is right, but a binding to the *meaning* (actions, risks, instructions) rather than the bytes would survive a
pure layout change.

## 5. Pins

The standard records no approval and pins nothing (section 4). The harness pins SKILL.md and every file by
sha256 under `x-cascode.pins`, and refuses to run a stale skill live. **Proposal:** a standard `pins` block with the
same shape. `check` reports stale files; nothing automatic beyond that.

## 6. Parameters

A standard policy returns calls with arguments, but the manifest cannot say where an argument's value comes from.
The harness asks a typed question per parameter, with options taken from the observation's candidates
(`x-cascode.actions.<a>.params.<p>.from`). **Proposal:** `policies.<p>.contract.params`, naming each argument and its
source.
