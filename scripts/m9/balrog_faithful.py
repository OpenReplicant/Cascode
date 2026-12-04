"""BALROG's naive agent on BabyAI with a Claude model on the user's plan (s1pair/experiment/balrog_naive.py).

    .venv/bin/python scripts/m9/balrog_faithful.py --model haiku --seeds 0-49 --workers 2 --out runs/m9-balrog-faithful-haiku
"""
import argparse
import json

from s1pair.experiment.balrog_naive import claude_code_generate, run
from s1pair.experiment.runner import parse_seeds

ap = argparse.ArgumentParser()
ap.add_argument("--model", default="haiku")
ap.add_argument("--seeds", default="0-49")
ap.add_argument("--workers", type=int, default=2)
ap.add_argument("--out", required=True)
a = ap.parse_args()
print(json.dumps(run(parse_seeds(a.seeds), a.out, claude_code_generate(a.model), workers=a.workers), indent=1))
