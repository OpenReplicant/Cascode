"""BALROG's naive agent on BabyAI with a Claude model on the user's plan (cascode/experiment/balrog_naive.py).

    .venv/bin/python scripts/m9/balrog_faithful.py --model haiku --seeds 0-49 --workers 2 --out runs/m9-balrog-faithful-haiku --env-file .env
"""
import argparse
import json

from cascode.experiment.balrog_naive import claude_code_generate, run
from cascode.experiment.runner import load_env_file, parse_seeds

ap = argparse.ArgumentParser()
ap.add_argument("--model", default="haiku")
ap.add_argument("--seeds", default="0-49")
ap.add_argument("--workers", type=int, default=2)
ap.add_argument("--out", required=True)
ap.add_argument("--env-file", default=None, help="KEY=VALUE lines, e.g. CLAUDE_CODE_OAUTH_TOKEN")
a = ap.parse_args()
if a.env_file:
    load_env_file(a.env_file)
print(json.dumps(run(parse_seeds(a.seeds), a.out, claude_code_generate(a.model), workers=a.workers), indent=1))
