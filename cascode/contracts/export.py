"""JSON Schema export of the c0 models into schemas/c0/*.json (contracts §0.4)."""
from __future__ import annotations

import json
from pathlib import Path

from .models import SCHEMA_MODELS


def schemas() -> dict[str, str]:
    return {f"{name}.json": json.dumps(m.model_json_schema(), indent=1, sort_keys=True) + "\n"
            for name, m in SCHEMA_MODELS.items()}


def write(root: str | Path) -> list[Path]:
    root = Path(root)
    root.mkdir(parents=True, exist_ok=True)
    out = []
    for name, text in schemas().items():
        p = root / name
        p.write_text(text)
        out.append(p)
    return out


if __name__ == "__main__":
    import sys
    for p in write(sys.argv[1] if len(sys.argv) > 1 else "schemas/c0"):
        print(p)
