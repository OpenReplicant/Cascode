"""The line between the module and its edges (2026-12-07; s1-specs/modules.md §10). The core drops into other
projects: it must not import an environment, an evaluator, the experiments or an optional backend. Those import the
core, never the other way. OpenEnv stays at the edge (plan.md decision 2)."""
import ast
from pathlib import Path

PKG = Path("cascode")
CORE = ["core", "skill", "calibration", "loop", "sandbox", "contracts", "s2", "bindings",
        "gateway.py", "models.py", "serve.py", "mcp_server.py", "novelty.py", "__init__.py"]
EDGE = ("envs", "evaluator", "experiment", "backends")


def imports(path: Path):
    tree = ast.parse(path.read_text())
    rel = path.relative_to(PKG).parts
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom):
            if node.level:                       # resolve a relative import against the file's package
                base = list(rel[:-1])[: len(rel) - node.level]
                yield ".".join(["cascode", *base, *(node.module.split(".") if node.module else [])])
                for a in node.names:             # `from .. import envs`
                    yield ".".join(["cascode", *base, *(node.module.split(".") if node.module else []), a.name])
            else:
                yield node.module or ""
        elif isinstance(node, ast.Import):
            for a in node.names:
                yield a.name


def test_the_core_imports_no_edge():
    bad = []
    for entry in CORE:
        p = PKG / entry
        for f in ([p] if p.is_file() else sorted(p.rglob("*.py"))):
            for m in imports(f):
                parts = m.split(".")
                if (parts[:1] == ["cascode"] and len(parts) > 1 and parts[1] in EDGE) or parts[0] == "openenv":
                    bad.append(f"{f}: {m}")
    assert not bad, "the core imports an edge module:\n" + "\n".join(bad)
