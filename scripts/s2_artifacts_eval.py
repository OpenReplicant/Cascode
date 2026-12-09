"""System 2 as a generator of reusable artifacts, admitted by feedback (plan §2e). First test, on PET.

    .venv/bin/python scripts/s2_artifacts_eval.py --data ../graphboard/bench/data/pet-spacy \
        --classifier runs/span-classifier-pet --model nim/nvidia/nemotron-3-ultra-550b-a55b --out runs/s2-artifacts-pet

Roles, kept apart:
- **Generator (System 2):** sees the span classifier's out-of-fold mistakes and some of its right answers, with the
  gold type, on dev documents of fold A only. It writes artifacts in a small declarative language (no code runs):
  rules (precondition -> type), guards (precondition -> hand off to a person) and lexicons (word lists rules use).
  Each carries a claim and a rationale.
- **Admission (the judge's side here):** on dev fold B, documents the generator never saw. A rule is admitted when the
  95% upper bound of its error where it fires is within the target and it does not lose to the classifier there.
  A guard is admitted when the classifier is wrong more often than right where it fires (Wilson lower bound >= 0.5).
- **Test, once:** the cascade puts admitted rules first (most precise first), then guards, then the classifier.

Labels reach the generator as evidence (generator role, between episodes) and never a decision prompt. Test gold is
read only to report.
"""
from __future__ import annotations

import argparse
import json
import os
import random
import re
import sys
import time
from pathlib import Path

import httpx

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from cascode.calibration.fit import isotonic, wilson_upper   # noqa: E402

NIM_CHAT = "https://integrate.api.nvidia.com/v1/chat/completions"
NONE = "not_an_entity"
LIST_KEYS = ("kind", "pos", "dep", "situation", "classifier_type")
WORD_KEYS = ("head_in", "text_in", "text_has_any", "first_word_in", "last_word_in", "prev_word_in", "next_word_in")
ALIASES = {"head": "head_in", "text": "text_in", "prev_word": "prev_word_in", "next_word": "next_word_in"}
NEGATABLE = {k.replace("_in", "_not_in") if k.endswith("_in") else k + "_not": k for k in WORD_KEYS + LIST_KEYS}
NUM_KEYS = ("n_words_min", "n_words_max", "classifier_score_below")
KEYS = set(LIST_KEYS) | set(WORD_KEYS) | set(NUM_KEYS) | {"text_regex"} | set(ALIASES) | set(NEGATABLE)


def wilson_lower(k: int, n: int, z: float = 1.959964) -> float:
    return 1.0 - wilson_upper(n - k, n, z) if n else 0.0  # lower bound of k/n = 1 - upper bound of (n-k)/n


def _words(s: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", s.lower())


def view(it: dict) -> dict:
    """What a precondition may read: parser fields, the span's words and its neighbours, the classifier's answer."""
    f = it.get("features") or {}
    before, after = _words(it["line"][:it["start"]]), _words(it["line"][it["end"]:])
    w = _words(it["span"])
    return {"kind": f.get("kind"), "pos": f.get("pos"), "dep": f.get("dep"), "situation": it.get("situation"),
            "head": (f.get("head") or "").lower(), "text": it["span"], "words": w,
            "prev": before[-1] if before else "", "next": after[0] if after else "",
            "classifier_type": it.get("clf_type"), "classifier_score": it.get("clf_score", 1.0)}


class Malformed(ValueError):
    pass


def compile_when(when: dict, lexicons: dict[str, list[str]]):
    """A precondition as a predicate over `view`. Every key must hold. Unknown keys or bad values: Malformed."""
    if not isinstance(when, dict) or not when:
        raise Malformed("empty or not an object")
    bad = set(when) - KEYS
    if bad:
        raise Malformed(f"unknown keys {sorted(bad)}")

    def words_of(v):
        out = []
        for x in (v if isinstance(v, list) else [v]):
            if isinstance(x, str) and x.startswith("@"):
                if x[1:] not in lexicons:
                    raise Malformed(f"unknown lexicon {x}")
                out += lexicons[x[1:]]
            elif isinstance(x, str):
                out.append(x)
            else:
                raise Malformed("word lists hold strings")
        return {w.lower().strip() for w in out if w.strip()}

    tests = []
    for k, v in when.items():
        k = ALIASES.get(k, k)
        if k in NEGATABLE:
            inner = compile_when({NEGATABLE[k]: v}, lexicons)
            tests.append(lambda x, inner=inner: not inner(x))
            continue
        if k in LIST_KEYS:
            vals = set(v if isinstance(v, list) else [v])
            tests.append(lambda x, k=k, vals=vals: x[k] in vals)
        elif k in WORD_KEYS:
            ws = words_of(v)
            if k == "head_in":
                tests.append(lambda x, ws=ws: x["head"] in ws)
            elif k == "text_in":
                tests.append(lambda x, ws=ws: " ".join(x["words"]) in ws)
            elif k == "text_has_any":
                tests.append(lambda x, ws=ws: bool(ws & set(x["words"])))
            elif k == "first_word_in":
                tests.append(lambda x, ws=ws: bool(x["words"]) and x["words"][0] in ws)
            elif k == "last_word_in":
                tests.append(lambda x, ws=ws: bool(x["words"]) and x["words"][-1] in ws)
            elif k == "prev_word_in":
                tests.append(lambda x, ws=ws: x["prev"] in ws)
            else:
                tests.append(lambda x, ws=ws: x["next"] in ws)
        elif k in NUM_KEYS:
            if not isinstance(v, (int, float)):
                raise Malformed(f"{k} needs a number")
            if k == "n_words_min":
                tests.append(lambda x, v=v: len(x["words"]) >= v)
            elif k == "n_words_max":
                tests.append(lambda x, v=v: len(x["words"]) <= v)
            else:
                tests.append(lambda x, v=v: x["classifier_score"] < v)
        else:  # text_regex
            if not isinstance(v, str) or len(v) > 200:
                raise Malformed("text_regex: a string of at most 200 characters")
            try:
                rx = re.compile(v, re.I)
            except re.error as exc:
                raise Malformed(f"text_regex: {exc}") from None
            tests.append(lambda x, rx=rx: rx.search(x["text"]) is not None)
    return lambda x: all(t(x) for t in tests)


def parse_artifacts(raw: list, types: list[str]) -> tuple[dict, list[dict]]:
    """Lexicons first (rules refer to them), then rules and guards. Malformed artifacts are kept, marked."""
    lexicons, out = {}, []
    for a in raw:
        if isinstance(a, dict) and a.get("kind") == "lexicon" and isinstance(a.get("name"), str) \
                and isinstance(a.get("words"), list):
            lexicons[a["name"]] = [str(w).lower() for w in a["words"]][:500]
    for a in raw:
        if not isinstance(a, dict):
            continue
        a = dict(a)
        if a.get("kind") == "lexicon":
            out.append({**a, "status": "lexicon"})
            continue
        try:
            if a.get("kind") not in ("rule", "guard"):
                raise Malformed(f"kind {a.get('kind')!r} is not testable here")
            if a["kind"] == "rule" and a.get("then") not in types:
                raise Malformed(f"then {a.get('then')!r} is not a type")
            a["_pred"] = compile_when(a.get("when"), lexicons)
            a["status"] = "proposed"
        except Malformed as exc:
            a["status"], a["malformed"] = "malformed", str(exc)
        out.append(a)
    return lexicons, out


def stats(a: dict, items: list[dict]) -> dict:
    fired = [it for it in items if a["_pred"](view(it))]
    n = len(fired)
    clf_wrong = sum(it["clf_type"] != it["gold"] for it in fired)
    s = {"fired": n, "classifier_wrong": clf_wrong}
    if a["kind"] == "rule":
        wrong = sum(a["then"] != it["gold"] for it in fired)
        s.update(wrong=wrong, precision=round(1 - wrong / n, 4) if n else None,
                 upper95_error=round(wilson_upper(wrong, n), 4) if n else None,
                 changes=sum(a["then"] != it["clf_type"] for it in fired), net_gain=clf_wrong - wrong)
    else:
        s.update(classifier_wrong_lower95=round(wilson_lower(clf_wrong, n), 4) if n else None)
    return s


def soft_trust(arts: list[dict], fit_items: list[dict], prior=(1.0, 1.0)):
    """Graded trust instead of admission (the user, 2026-12-07): every parsed rule and guard keeps a Beta posterior
    from its outcomes on `fit_items`; the classifier's score is calibrated (isotonic) on the same items. Returns
    decide(item) -> (answer or None for a person, confidence, source)."""
    curve = isotonic([it["clf_score"] for it in fit_items], [1.0 if it["clf_type"] == it["gold"] else 0.0 for it in fit_items])
    trust = []
    for x in arts:
        if x["status"] not in ("proposed", "admitted", "rejected"):
            continue
        fired = [it for it in fit_items if x["_pred"](view(it))]
        if x["kind"] == "rule":
            k = sum(it["gold"] == x["then"] for it in fired)
        else:                                   # a guard: how often the classifier is right where it fires
            k = sum(it["gold"] == it["clf_type"] for it in fired)
        trust.append((x, (prior[0] + k) / (prior[0] + prior[1] + len(fired)), len(fired)))

    def decide(it, threshold=0.0):
        v = view(it)
        clf_p = curve(it["clf_score"])
        best = (it["clf_type"], clf_p, "classifier")
        for x, t, n in trust:
            if not x["_pred"](v):
                continue
            if x["kind"] == "guard" and n:
                clf_p = min(clf_p, t)           # the guard's evidence about the classifier here
                if best[2] == "classifier":
                    best = (it["clf_type"], clf_p, "classifier")
            elif x["kind"] == "rule" and t > best[1]:
                best = (x["then"], t, "rule")
        return best if best[1] >= threshold else (None, best[1], "person")
    return decide


def admit(a: dict, s: dict, target: float, min_support: int) -> tuple[bool, str]:
    if s["fired"] < min_support:
        return False, f"fired {s['fired']} < {min_support}"
    if a["kind"] == "rule":
        if s["upper95_error"] > target:
            return False, f"error upper bound {s['upper95_error']} > {target}"
        if s["net_gain"] < 0:
            return False, f"loses {-s['net_gain']} to the classifier"
        if s["changes"] == 0:
            return False, "never changes the classifier's answer"
        return True, "admitted"
    if s["classifier_wrong_lower95"] < 0.5:
        return False, f"classifier wrong lower bound {s['classifier_wrong_lower95']} < 0.5"
    return True, "admitted"


PROMPT = """You improve a labelling system by writing REUSABLE ARTIFACTS, not by labelling cases one at a time.

Task: each case is a text span in a sentence from a business-process description. Its type is one of:
{types}

A cheap classifier labels every span. Below are cases with what the classifier said and the correct type: mostly its
mistakes, some of its right answers for contrast. Find the PATTERNS behind its mistakes and write artifacts that fix
whole groups of future cases. Your artifacts will be tested on documents you have not seen; only those whose claims
hold there will be used, so prefer general, precise artifacts over memorising these cases.

Artifact kinds (JSON):
- {{"kind": "lexicon", "name": "activity_verbs", "words": ["send", "check", ...], "rationale": "..."}}
  A word list that rules refer to as "@name".
- {{"kind": "rule", "when": {{...}}, "then": "<type>", "claim": {{"precision": 0.95}}, "rationale": "..."}}
  Where the precondition holds, answer <type> instead of the classifier.
- {{"kind": "guard", "when": {{...}}, "claim": {{"classifier_error_rate": 0.6}}, "rationale": "..."}}
  Where the precondition holds, the case is too ambiguous: send it to a person.

A precondition "when" is an object; ALL its keys must hold. Keys:
  kind, pos, dep, situation, classifier_type: a value or a list of values (exact match)
  head_in, text_in, text_has_any, first_word_in, last_word_in, prev_word_in, next_word_in: words or "@lexicon"
    (head = the span's head lemma; text_in = the whole span, lowercased; prev/next = the word just before/after)
  any of the above with _not_in / _not (e.g. "next_word_not_in", "dep_not"): must NOT match
  n_words_min, n_words_max: numbers;  classifier_score_below: a number in [0,1];  text_regex: a regex on the span

Fields seen in cases: kind (chunk / verb / ...), pos, dep, situation, head.
Write 10 to 25 artifacts. Reply with ONE JSON object: {{"artifacts": [...]}} and nothing else.

Cases (span in [brackets]; fields; classifier -> correct):
{cases}
"""


REFINE = """You wrote these artifacts. Each was run on the evidence documents (the same documents as your examples;
the documents used to accept artifacts are still unseen). For each rule: where it fired, how often its answer was
right ("precision"), and "net" = cases it fixes minus cases it breaks compared with the classifier. For each guard:
where it fired, how often the classifier was wrong there. Counterexamples show where a rule was wrong.

A rule is accepted only if, on unseen documents, it is wrong at most {target:.0%} of the time where it fires AND
it changes some of the classifier's answers without losing to it. A guard is accepted only where the classifier is
wrong more often than right. Artifacts that fire on fewer than {min_support} unseen cases are not accepted: prefer
preconditions that generalise.

Revise: keep what works, tighten preconditions that fire too broadly, drop what cannot work, and add new artifacts
from the counterexamples. Reply with the COMPLETE new list as ONE JSON object {{"artifacts": [...]}} (lexicons too).
Same language as before:
{language}

Results:
{results}
"""


def result_lines(arts: list[dict], evid: list[dict], per: int = 3) -> str:
    lines = []
    for x in arts:
        if x["status"] == "lexicon":
            lines.append(f"- lexicon @{x.get('name')}: {len(x.get('words') or [])} words")
            continue
        if x["status"] == "malformed":
            lines.append(f"- {x.get('kind')} {json.dumps(x.get('when'))} -> MALFORMED: {x.get('malformed')}")
            continue
        st = stats(x, evid)
        head = f"- {x['kind']} {json.dumps(x['when'])} -> {x.get('then', 'person')}: fired {st['fired']}"
        if x["kind"] == "rule":
            head += f", precision {st['precision']}, net {st['net_gain']:+d}"
            bad = [it for it in evid if x["_pred"](view(it)) and it["gold"] != x["then"]][:per]
            lines.append(head + "".join("\n    counterexample: " + case_line(it).replace("\n", "\n    ") for it in bad))
        else:
            lines.append(head + f", classifier wrong {st['classifier_wrong']}/{st['fired']}")
    return "\n".join(lines)


def case_line(it: dict) -> str:
    f = it.get("features") or {}
    line = it["line"][:it["start"]] + "[" + it["span"] + "]" + it["line"][it["end"]:]
    return (f"- {line.strip()}\n  kind={f.get('kind')} pos={f.get('pos')} dep={f.get('dep')} head={f.get('head')} "
            f"| classifier: {it['clf_type']} ({it['clf_score']:.2f}) -> correct: {it['gold']}")


def generate(model: str, prompt: str, key: str, log: Path, field: str = "artifacts") -> list:
    body = {"model": model, "messages": [{"role": "user", "content": prompt}], "max_tokens": 48000, "temperature": 0.3}
    for attempt in range(3):
        t = time.time()
        try:
            r = httpx.post(NIM_CHAT, headers={"Authorization": f"Bearer {key}"}, json=body, timeout=1800)
        except httpx.HTTPError as exc:
            print(f"  generator call failed ({exc!r}); retrying", file=sys.stderr)
            time.sleep(15 * (attempt + 1))
            continue
        if r.status_code != 200:
            print(f"  generator HTTP {r.status_code}: {r.text[:200]}", file=sys.stderr)
            time.sleep(10 * (attempt + 1))
            continue
        msg = r.json()["choices"][0]["message"]
        text = msg.get("content") or ""
        with open(log, "a") as f:
            f.write(json.dumps({"seconds": round(time.time() - t, 1), "usage": r.json().get("usage"),
                                "content": text}) + "\n")
        text = re.sub(r"<think>.*?</think>", "", text, flags=re.S)
        i, j = text.find("{"), text.rfind("}")
        try:
            return json.loads(text[i:j + 1])[field]
        except (ValueError, KeyError, TypeError) as exc:
            print(f"  generator reply not parsed ({exc!r}); retrying", file=sys.stderr)
    return []


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--classifier", default="runs/span-classifier-pet")
    ap.add_argument("--model", default="nim/nvidia/nemotron-3-ultra-550b-a55b")
    ap.add_argument("--calls", type=int, default=3, help="generator calls, each on a different evidence sample")
    ap.add_argument("--errors-per-call", type=int, default=70)
    ap.add_argument("--rights-per-call", type=int, default=30)
    ap.add_argument("--target", type=float, default=0.10)
    ap.add_argument("--min-support", type=int, default=8)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--rounds", type=int, default=2, help="revisions on the evidence fold after the first proposals")
    ap.add_argument("--reuse", action="store_true", help="re-judge the artifacts already in --out (no new calls)")
    ap.add_argument("--out", default="runs/s2-artifacts-pet")
    a = ap.parse_args(argv)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    from span_classifier_eval import load_split
    data = Path(a.data)
    dev, test = load_split(data, "dev"), load_split(data, "test")
    types = list(json.loads((data / "doclabel" / "ontology.json").read_text())["types"]) + [NONE]
    for name, items, fn in (("dev", dev, "dev_oof_predictions.jsonl"), ("test", test, "test_predictions.jsonl")):
        pred = {json.loads(l)["id"]: json.loads(l) for l in open(Path(a.classifier) / fn)}
        for it in items:
            p = pred[f"{it['doc_id']}#{it['cand_id']}"]
            it["clf_type"], it["clf_score"] = p["type"], p["score"]

    docs = sorted({it["doc_id"] for it in dev})                 # alternate documents: balanced, deterministic
    fold = lambda d: docs.index(d) % 2                           # noqa: E731
    evid = [it for it in dev if fold(it["doc_id"]) == 0]
    adm = [it for it in dev if fold(it["doc_id"]) == 1]
    print(f"dev fold A (evidence) {len(evid)} spans, fold B (admission) {len(adm)}, test {len(test)}", file=sys.stderr)

    raw_path = out / "artifacts_raw.json"
    if a.reuse and raw_path.exists():
        raw = json.loads(raw_path.read_text())
    else:
        key = os.environ.get("NVIDIA_API_KEY") or sys.exit("NVIDIA_API_KEY is not set (use --env-file style export)")
        model = a.model.split("/", 1)[1] if a.model.startswith("nim/") else a.model
        rng = random.Random(a.seed)
        errs = [it for it in evid if it["clf_type"] != it["gold"]]
        rights = [it for it in evid if it["clf_type"] == it["gold"]]
        raw = []
        for c in range(a.calls):
            sample = rng.sample(errs, min(a.errors_per_call, len(errs))) + rng.sample(rights, min(a.rights_per_call, len(rights)))
            rng.shuffle(sample)
            prompt = PROMPT.format(types="\n".join(f"- {t}" for t in types), cases="\n".join(case_line(it) for it in sample))
            got = generate(model, prompt, key, out / "generator_log.jsonl")
            print(f"  call {c + 1}/{a.calls}: {len(got)} artifacts", file=sys.stderr)
            for g in got:
                if isinstance(g, dict):
                    g["call"] = c
            raw += got
        raw_path.write_text(json.dumps(raw, indent=1))

    rounds = [raw]
    for r in range(a.rounds):
        key = os.environ.get("NVIDIA_API_KEY") or sys.exit("NVIDIA_API_KEY is not set")
        model = a.model.split("/", 1)[1] if a.model.startswith("nim/") else a.model
        _, cur = parse_artifacts(rounds[-1], types)
        lang = PROMPT.split("Artifact kinds (JSON):")[1].split("Write 10 to 25")[0]
        prompt = REFINE.format(target=a.target, min_support=a.min_support, language=lang,
                               results=result_lines(cur, evid))
        got = generate(model, prompt, key, out / "generator_log.jsonl")
        print(f"  revision {r + 1}/{a.rounds}: {len(got)} artifacts", file=sys.stderr)
        if not got:
            break
        rounds.append([g for g in got if isinstance(g, dict)])
        (out / f"artifacts_round{r + 1}.json").write_text(json.dumps(rounds[-1], indent=1))
    history = []
    for i, rr in enumerate(rounds):                 # evidence-fold quality per round (never the admission fold)
        _, cur = parse_artifacts(rr, types)
        rs = [stats(x, evid) for x in cur if x["status"] == "proposed" and x["kind"] == "rule"]
        history.append({"round": i, "artifacts": len(cur), "malformed": sum(x["status"] == "malformed" for x in cur),
                        "rules": len(rs), "rules_net_positive_on_A": sum(st["net_gain"] > 0 for st in rs),
                        "rules_precise_on_A": sum((st["precision"] or 0) >= 0.9 and st["fired"] >= a.min_support for st in rs)})
    raw = rounds[-1]

    # lexicons are shared across calls by name (a later call's list of the same name replaces an earlier one's)
    lexicons, arts = parse_artifacts(raw, types)
    for x in arts:
        if x["status"] != "proposed":
            continue
        x["fold_a"], x["fold_b"] = stats(x, evid), stats(x, adm)
        ok, why = admit(x, x["fold_b"], a.target, a.min_support)
        x["status"], x["why"] = ("admitted" if ok else "rejected"), why
        claim = (x.get("claim") or {}).get("precision")
        if x["kind"] == "rule" and isinstance(claim, (int, float)) and x["fold_b"]["precision"] is not None:
            x["claim_gap"] = round(x["fold_b"]["precision"] - float(claim), 4)

    rules = sorted([x for x in arts if x["status"] == "admitted" and x["kind"] == "rule"],
                   key=lambda x: (-x["fold_b"]["precision"], -x["fold_b"]["fired"]))
    guards = [x for x in arts if x["status"] == "admitted" and x["kind"] == "guard"]

    def cascade(items):
        res = {"n": len(items), "by_rule": 0, "rule_wrong": 0, "by_guard": 0, "by_classifier": 0, "classifier_wrong": 0,
               "answered_right": 0}
        for it in items:
            v = view(it)
            r = next((x for x in rules if x["_pred"](v)), None)
            if r is not None:
                res["by_rule"] += 1
                res["rule_wrong"] += r["then"] != it["gold"]
                res["answered_right"] += r["then"] == it["gold"]
            elif any(g["_pred"](v) for g in guards):
                res["by_guard"] += 1
            else:
                res["by_classifier"] += 1
                res["classifier_wrong"] += it["clf_type"] != it["gold"]
                res["answered_right"] += it["clf_type"] == it["gold"]
        answered = res["n"] - res["by_guard"]
        res["accuracy_among_answered"] = round(res["answered_right"] / answered, 4) if answered else None
        res["accuracy_guards_resolved_by_person"] = round((res["answered_right"] + res["by_guard"]) / res["n"], 4)
        res["rules_only_accuracy"] = round((res["n"] - res["rule_wrong"] - sum(
            it["clf_type"] != it["gold"] for it in items if not any(x["_pred"](view(it)) for x in rules))) / res["n"], 4)
        res["classifier_alone"] = round(sum(it["clf_type"] == it["gold"] for it in items) / res["n"], 4)
        res["person_share"] = round(res["by_guard"] / res["n"], 4)
        return res

    counts = {}
    for x in arts:
        counts[f"{x['kind']}/{x['status']}"] = counts.get(f"{x['kind']}/{x['status']}", 0) + 1
    report = {"model": a.model, "calls": a.calls, "target": a.target, "min_support": a.min_support,
              "spans": {"fold_a": len(evid), "fold_b": len(adm), "test": len(test)}, "artifacts": counts,
              "lexicons": {k: len(v) for k, v in lexicons.items()},
              "rounds_on_evidence": history, "admitted_rules": len(rules), "admitted_guards": len(guards),
              "fold_b": cascade(adm), "test": cascade(test)}
    gaps = [x["claim_gap"] for x in arts if "claim_gap" in x]
    if gaps:
        report["rule_claims_minus_observed_precision_mean"] = round(-sum(gaps) / len(gaps), 4)
    # graded trust: no admission step; trust fitted on fold B (never seen by the generator), judged on test
    decide = soft_trust(arts, adm)
    curve_rows = []
    for th in (0.0, 0.5, 0.6, 0.7, 0.8, 0.9):
        res = [decide(it, th) for it in test]
        answered = [(r, it) for r, it in zip(res, test) if r[0] is not None]
        right = sum(r[0] == it["gold"] for r, it in answered)
        curve_rows.append({"threshold": th, "person_share": round(1 - len(answered) / len(test), 4),
                           "accuracy_among_answered": round(right / len(answered), 4) if answered else None,
                           "accuracy_person_resolves_rest": round((right + len(test) - len(answered)) / len(test), 4),
                           "by_rule": sum(r[2] == "rule" for r, _ in answered),
                           "rule_right": sum(r[2] == "rule" and r[0] == it["gold"] for r, it in answered)})
    base = []
    cl_curve = isotonic([it["clf_score"] for it in adm], [1.0 if it["clf_type"] == it["gold"] else 0.0 for it in adm])
    for th in (0.0, 0.5, 0.6, 0.7, 0.8, 0.9):
        ans = [it for it in test if cl_curve(it["clf_score"]) >= th]
        base.append({"threshold": th, "person_share": round(1 - len(ans) / len(test), 4),
                     "accuracy_among_answered": round(sum(it["clf_type"] == it["gold"] for it in ans) / len(ans), 4) if ans else None})
    report["graded_trust_test"] = curve_rows
    report["classifier_alone_gated_test"] = base
    (out / "report.json").write_text(json.dumps(report, indent=1) + "\n")
    with open(out / "artifacts.jsonl", "w") as f:
        for x in arts:
            f.write(json.dumps({k: v for k, v in x.items() if k != "_pred"}) + "\n")
    print(json.dumps(report, indent=1))
    for x in rules + guards:
        print(f"{x['kind']:5s} {json.dumps(x['when'])[:110]} -> {x.get('then', 'person')}  B:{x['fold_b']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
