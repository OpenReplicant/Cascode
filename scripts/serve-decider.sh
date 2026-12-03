#!/usr/bin/env bash
# A local decision model (GGUF) on the GPU, TypeSafe-compatible /v1/systemone.
#   MODEL=~/user_data/models/pplx-decider-flash-v1.3-Q8_0.gguf PORT=8092 scripts/serve-decider.sh [extra llama-server args]
# v1.3 with its own prompt (protocol v4) and noncausal full attention:
#   MODEL=~/user_data/models/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf scripts/serve-decider.sh
# (that GGUF carries the v1.3 template and qwen35.attention.causal = false; built by scripts/decider-v13-gguf/)
exec "$HOME/llama.cpp/build/bin/llama-server" \
  -m "${MODEL:-$HOME/user_data/models/pplx-decider-flash-v1.2-Q8_0.gguf}" \
  -ngl 99 -c 8192 -np 1 -b 4096 -ub 4096 --host 127.0.0.1 --port "${PORT:-8092}" "$@"
