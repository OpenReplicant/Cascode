"""System 2 writes questions; System 1 answers them (plan §2e, harness-spec item 32). PET doclabel as the test bed.

    # the decision model through Substrate's gateway (or direct: leave the gateway variables unset)
    CASCODE_GATEWAY_URL=http://127.0.0.1:8090 CASCODE_GATEWAY_KEY=... CASCODE_DECIDER_MODEL=local/<gguf> NVIDIA_API_KEY=... \
    .venv/bin/python scripts/s2_questions_eval.py --data ../graphboard/bench/data/pet-spacy --out runs/s2-questions-pet

For the harness and the skills standard, this tests one artifact kind: **a skill's own questions**
(`questions.yaml` in the skill, a proposed standard extension). System 2 writes yes/no questions, and the decision model
answers them per span at run time, locally and cheaply. What the questions add is measured, so System 2's say-so
never decides it:
- each question's information, as AUROC on held-back documents (does "yes" pick out the type it claims?);
- the span classifier with the answers as features, against the same classifier without them: accuracy, and the
  gated curve (share sent to a person, accuracy among the rest). Handing off to a person is a normal outcome; the
  curve shows its price.

Rounds:
1. The generator (NIM) sees the classifier's mistakes on dev fold A, with gold (generator role, between episodes)
   and writes questions.
2. The decision model answers every question on every span.
3. The generator sees each question's AUROC on fold A and revises once.
The fit and the gate use dev, out of fold by document; test is judged once. Gold never reaches the decision model.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import random
import re
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from cascode.backends import span_classifier as sc                     # noqa: E402
from cascode.calibration.fit import isotonic                            # noqa: E402
from s2_artifacts_eval import case_line, generate                      # noqa: E402
from progress_proxy_eval import auroc                                  # noqa: E402

PROMPT = """You improve a labelling system by writing QUESTIONS that a small, fast model will answer for every case.

Task: each case is a text span (in [brackets]) in a sentence from a business-process description. Its type is one of:
{types}

A small decision model can answer any yes/no question about a case (it reads the previous sentence, the sentence,
and the bracketed span) with a probability of "yes", in half a second, locally. A classifier then combines those
answers with what it already knows. Below are cases the classifier gets wrong (and some it gets right), with the
correct type. Write questions whose answers would SEPARATE the types where the classifier is confused. The
classifier already knows the parser fields shown, so ask about meaning in context: what the span does in the
process, who acts, what is passed on, whether it is a whole entity or a fragment, and the labelling conventions
these cases reveal.

Each question: {{"id": "short_snake_case", "question": "Is the bracketed span ...?", "yes_means": "<one type>",
"claim": {{"auroc": 0.8}}, "rationale": "..."}}. "yes_means" is the type a "yes" points to. Questions must be
answerable from the text alone; refer to "the bracketed span".
Write 8 to 12 questions. Reply with ONE JSON object: {{"questions": [...]}} and nothing else.

Cases (span in [brackets]; fields; classifier -> correct):
{cases}
"""

REVISE = """You wrote these questions. The small model answered each on every evidence case (the same documents as
your examples; the documents used to judge are still unseen). For each: AUROC of P(yes) for picking out its
"yes_means" type (0.5 = no information; below 0.5 = it points the other way), and how much the classifier's mistakes
differ from its right answers in P(yes) (gap; larger = more useful where the classifier errs). Examples show cases
where the answer pointed the wrong way.

Revise: keep informative questions (reword to sharpen them), drop uninformative ones, add new ones aimed at the
classifier's remaining confusions. Reply with the COMPLETE list (8 to 12) as ONE JSON object {{"questions": [...]}},
same format as before.

Results:
{results}
"""


def state_of(it: dict) -> str:
    line = it["line"][:it["start"]] + "[" + it["span"] + "]" + it["line"][it["end"]:]
    prev = (it.get("previous_line") or "").strip()
    return (f"Previous sentence: {prev}\n" if prev else "") + f"Sentence: {line.strip()}\nBracketed span: \"{it['span']}\""


def qkey(q: dict) -> str:
    return hashlib.sha256(q["question"].encode()).hexdigest()[:12]


def ask_all(decider, items: list[dict], questions: list[dict], cache_path: Path) -> None:
    """Fill it["questions"][qid] = P(yes) for every item and question, from the cache or the decision model."""
    cache = {}
    if cache_path.exists():
        for line in open(cache_path):
            d = json.loads(line)
            cache[(d["id"], d["q"])] = d["p"]
    by_key = {qkey(q): q for q in questions}
    t0, calls = time.time(), 0
    with open(cache_path, "a") as f:
        for n, it in enumerate(items):
            iid = f"{it['doc_id']}#{it['cand_id']}"
            missing = [k for k in by_key if (iid, k) not in cache]
            if missing:
                d = decider.decide(state_of(it), {k: {"type": "noul", "instructions": by_key[k]["question"]} for k in missing})
                calls += 1
                for k in missing:
                    p = float(((d.answers or {}).get(k) or {}).get("noul", 0.5))
                    cache[(iid, k)] = p
                    f.write(json.dumps({"id": iid, "q": k, "p": p}) + "\n")
            it["questions"] = {by_key[k]["id"]: cache[(iid, k)] for k in by_key}
            if calls and n % 250 == 0:
                print(f"    {n}/{len(items)} spans, {calls} decider calls, {time.time() - t0:.0f}s", file=sys.stderr)


def question_stats(items: list[dict], q: dict) -> dict:
    ps = [it["questions"][q["id"]] for it in items]
    pos = [p for p, it in zip(ps, items) if it["gold"] == q["yes_means"]]
    neg = [p for p, it in zip(ps, items) if it["gold"] != q["yes_means"]]
    err = [p for p, it in zip(ps, items) if it["clf_type"] != it["gold"]]
    ok = [p for p, it in zip(ps, items) if it["clf_type"] == it["gold"]]
    return {"auroc": round(auroc(pos, neg), 4), "gap_errors_vs_right": round(abs(np.mean(err) - np.mean(ok)), 4)
            if err and ok else None, "mean_yes": round(float(np.mean(ps)), 4)}


def parse_questions(raw, types: list[str]) -> list[dict]:
    out, seen = [], set()
    for q in raw or []:
        if not isinstance(q, dict) or not isinstance(q.get("question"), str) or q.get("yes_means") not in types:
            continue
        qid = re.sub(r"[^a-z0-9_]", "_", str(q.get("id") or "q").lower())[:40] or "q"
        while qid in seen:
            qid += "_"
        seen.add(qid)
        out.append({"id": qid, "question": q["question"].strip()[:400], "yes_means": q["yes_means"],
                    "claim": q.get("claim"), "rationale": q.get("rationale")})
    return out


def gated_curve(P_dev, y_dev, P_test, y_test, ths=(0.0, 0.5, 0.6, 0.7, 0.8, 0.9)) -> list[dict]:
    conf_dev, right_dev = P_dev.max(1), (P_dev.argmax(1) == y_dev).astype(float)
    curve = isotonic(list(map(float, conf_dev)), list(map(float, right_dev)))
    c_test = np.array([curve(float(c)) for c in P_test.max(1)])
    right = P_test.argmax(1) == y_test
    rows = []
    for th in ths:
        go = c_test >= th
        rows.append({"threshold": th, "to_person": round(1 - go.mean(), 4),
                     "accuracy_among_answered": round(float(right[go].mean()), 4) if go.any() else None,
                     "accuracy_person_resolves_rest": round(float((right | ~go).mean()), 4)})
    return rows


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--classifier", default="runs/span-classifier-pet")
    ap.add_argument("--model", default="nim/nvidia/nemotron-3-ultra-550b-a55b")
    ap.add_argument("--s1-model", default="http://127.0.0.1:8092")
    ap.add_argument("--embed-url", default="http://127.0.0.1:1234")
    ap.add_argument("--embed-model", default="text-embedding-embeddinggemma-300m")
    ap.add_argument("--errors", type=int, default=70)
    ap.add_argument("--rights", type=int, default=30)
    ap.add_argument("--revise", type=int, default=1)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--out", default="runs/s2-questions-pet")
    a = ap.parse_args(argv)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    from span_classifier_eval import load_split
    from cascode.experiment.runner import make_s1
    data = Path(a.data)
    dev, test = load_split(data, "dev"), load_split(data, "test")
    types = list(json.loads((data / "doclabel" / "ontology.json").read_text())["types"]) + [sc.NONE]
    for items, fn in ((dev, "dev_oof_predictions.jsonl"), (test, "test_predictions.jsonl")):
        pred = {json.loads(l)["id"]: json.loads(l) for l in open(Path(a.classifier) / fn)}
        for it in items:
            p = pred[f"{it['doc_id']}#{it['cand_id']}"]
            it["clf_type"], it["clf_score"] = p["type"], p["score"]
    dec = {}                                  # the decision model's scores as features, as the 0.718 classifier had
    dpath = data / "decisions" / "decisions.jsonl"
    if dpath.exists():
        for line in open(dpath):
            d = json.loads(line)
            dec[d["id"]] = d["scores"]
    for it in dev + test:
        it["scores"] = dec.get(f"{it['doc_id']}#{it['cand_id']}")
    docs = sorted({it["doc_id"] for it in dev})
    evid = [it for it in dev if docs.index(it["doc_id"]) % 2 == 0]
    print(f"dev {len(dev)} (fold A {len(evid)}), test {len(test)}", file=sys.stderr)

    decider, binding = make_s1("systemone", a.s1_model)
    key = os.environ.get("NVIDIA_API_KEY") or sys.exit("NVIDIA_API_KEY is not set")
    model = a.model.split("/", 1)[1] if a.model.startswith("nim/") else a.model
    cache = out / "answers.jsonl"
    rng = random.Random(a.seed)

    rounds = []
    qpath = out / "questions_round0.json"
    if qpath.exists():
        qs = json.loads(qpath.read_text())
    else:
        errs = [it for it in evid if it["clf_type"] != it["gold"]]
        rights = [it for it in evid if it["clf_type"] == it["gold"]]
        sample = rng.sample(errs, min(a.errors, len(errs))) + rng.sample(rights, min(a.rights, len(rights)))
        rng.shuffle(sample)
        raw = None
        for _ in range(3):
            got = generate(model, PROMPT.format(types="\n".join(f"- {t}" for t in types),
                                                cases="\n".join(case_line(it) for it in sample)), key,
                           out / "generator_log.jsonl", field="questions")
            qs = parse_questions(got, types)
            if qs:
                break
        qpath.write_text(json.dumps(qs, indent=1))
    print(f"  round 0: {len(qs)} questions", file=sys.stderr)
    rounds.append(qs)
    for r in range(a.revise):
        ask_all(decider, evid, rounds[-1], cache)
        lines = []
        for q in rounds[-1]:
            st = question_stats(evid, q)
            wrong_way = [it for it in evid if (it["gold"] == q["yes_means"]) != (it["questions"][q["id"]] >= 0.5)][:2]
            lines.append(f"- {q['id']}: \"{q['question']}\" yes_means={q['yes_means']} -> AUROC {st['auroc']}, gap "
                         f"{st['gap_errors_vs_right']}, mean P(yes) {st['mean_yes']}" +
                         "".join(f"\n    wrong way (P(yes)={it['questions'][q['id']]:.2f}): " +
                                 case_line(it).replace("\n", "\n    ") for it in wrong_way))
        rpath = out / f"questions_round{r + 1}.json"
        if rpath.exists():
            nq = json.loads(rpath.read_text())
        else:
            nq = parse_questions(generate(model, REVISE.format(results="\n".join(lines)), key,
                                          out / "generator_log.jsonl", field="questions"), types)
            if nq:
                rpath.write_text(json.dumps(nq, indent=1))
        print(f"  revision {r + 1}: {len(nq)} questions", file=sys.stderr)
        if not nq:
            break
        rounds.append(nq)

    final = rounds[-1]
    print(f"  asking {len(final)} questions on {len(dev) + len(test)} spans", file=sys.stderr)
    ask_all(decider, dev + test, final, cache)

    # the classifier with and without the answers (same embeddings, same folds)
    emb = sc.Embedder(a.embed_url, a.embed_model, cache_dir="runs/embeddings-cache")
    E = {n: (emb.embed([it["span"] for it in items]), emb.embed([sc.mark(it) for it in items]))
         for n, items in (("dev", dev), ("test", test))}
    cix = {c: i for i, c in enumerate(types)}
    y_dev = np.array([cix[it["gold"]] for it in dev])
    y_test = np.array([cix[it["gold"]] for it in test])
    report = {"generator": a.model, "decider_binding": binding, "embedder": emb.name,
              "rounds": [[q["id"] for q in r] for r in rounds], "questions": [], "arms": {}}
    for q in final:
        report["questions"].append({**{k: q[k] for k in ("id", "question", "yes_means", "claim")},
                                    "dev_fold_a": question_stats(evid, q),
                                    "dev_fold_b": question_stats([it for it in dev if it not in evid], q)})
    held = {}
    for arm, with_q in (("classifier", False), ("classifier+questions", True)):
        saved = [it.get("questions") for it in dev + test]
        if not with_q:
            for it in dev + test:
                it["questions"] = None
        P_oof = sc.out_of_fold(dev, y_dev, E["dev"], len(types))
        fz, mdl = sc.fit_full(dev, y_dev, E["dev"], len(types))
        P_test = mdl.predict_proba(fz.transform(test, *E["test"]))
        for it, s in zip(dev + test, saved):
            it["questions"] = s
        held[arm] = P_test
        report["arms"][arm] = {"dev_oof_accuracy": round(float((P_oof.argmax(1) == y_dev).mean()), 4),
                               "test_accuracy": round(float((P_test.argmax(1) == y_test).mean()), 4),
                               "test_gated": gated_curve(P_oof, y_dev, P_test, y_test)}
    a_ok, b_ok = held["classifier"].argmax(1) == y_test, held["classifier+questions"].argmax(1) == y_test
    report["test_paired"] = {"fixed": int((~a_ok & b_ok).sum()), "broken": int((a_ok & ~b_ok).sum())}
    (out / "report.json").write_text(json.dumps(report, indent=1) + "\n")
    print(json.dumps({k: report[k] for k in ("arms", "test_paired")}, indent=1))
    for q in report["questions"]:
        print(f"{q['id']:32s} yes->{q['yes_means']:14s} AUROC A {q['dev_fold_a']['auroc']}  B {q['dev_fold_b']['auroc']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
