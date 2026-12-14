"""Policy executable (system1-skills v0, section 4): returns the call System 1 decided. The harness, not this
script, decides; the standard's reference runner calls it only if an adapter it can run matched."""
import json
import sys

request = json.load(sys.stdin)
decided = (request.get("features") or {}).get("decided") or {}
print(json.dumps({"calls": [{"tool": request["policy"], "arguments": decided.get("params") or {}}]}))
