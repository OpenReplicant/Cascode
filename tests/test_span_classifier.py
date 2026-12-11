"""The span classifier backend (harness-spec M9 step 3 item 20), offline: a fake embedder, synthetic spans."""
import pytest

np = pytest.importorskip("numpy")  # the backends extra

from cascode.backends import span_classifier as sc


def _items(n, seed=0):
    rng = np.random.default_rng(seed)
    out = []
    for i in range(n):
        verb = bool(rng.integers(0, 2))
        out.append({"doc_id": f"d{i % 9}", "span": "go" if verb else "clerk", "line": "the clerk goes", "start": 0,
                    "end": 2, "situation": "verb" if verb else "chunk/nsubj",
                    "features": {"kind": "verb" if verb else "chunk", "pos": "VERB" if verb else "NOUN",
                                 "dep": "ROOT" if verb else "nsubj", "head": "go" if verb else "clerk"},
                    "scores": None})
    return out


def test_learns_a_separable_rule_and_scores_out_of_fold_by_document():
    items = _items(180)
    y = np.array([0 if it["situation"] == "verb" else 1 for it in items])
    E = (np.zeros((180, 4), np.float32), np.zeros((180, 4), np.float32))
    P = sc.out_of_fold(items, y, E, 2, k=3, steps=200)
    assert (P.argmax(1) == y).mean() == 1.0
    folds = {sc.fold_of(it["doc_id"], 3) for it in items}
    assert len(folds) > 1                       # documents spread over folds; one document never on both sides


def test_unseen_values_get_their_own_column_and_missing_scores_a_flag():
    fz = sc.Featurizer().fit(_items(20))
    it = dict(_items(1)[0], situation="chunk/new", features={"kind": "chunk", "pos": "X", "dep": "?", "head": "zz"})
    X = fz.transform([it], np.zeros((1, 2)), np.zeros((1, 2)))
    assert X.shape[1] == sum(len(v) + 1 for v in fz.vocab.values()) + 3 + 4
    assert X[0, -5] == 1.0                      # the decision model's scores are absent: flag set


def test_embedder_is_named_cached_and_part_of_the_bound(tmp_path):
    e = sc.Embedder("http://x", "m1", cache_dir=tmp_path, provider="lmstudio")
    calls = []
    e._post = lambda texts: calls.append(list(texts)) or [[3.0, 4.0] for _ in texts]
    v = e.embed(["a", "b", "a"])
    assert np.allclose(v[0], [0.6, 0.8]) and calls == [["a", "b"]]
    e.embed(["a", "b"])
    assert len(calls) == 1                      # served from the cache
    b1 = sc.bound_to(e.name, "sha", ["A", sc.NONE])
    b2 = sc.bound_to("lmstudio/m2", "sha", ["A", sc.NONE])
    assert b1["model"] == "softmax+lmstudio/m1" and b1 != b2


def test_mark_shows_the_span_in_its_line():
    assert sc.mark({"line": "the clerk goes", "start": 4, "end": 9}) == "the [[clerk]] goes"
