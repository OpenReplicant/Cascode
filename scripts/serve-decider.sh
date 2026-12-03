#!/usr/bin/env bash
# A local decision model (GGUF) on the GPU, TypeSafe-compatible /v1/systemone.
#   MODEL=~/user_data/models/pplx-decider-flash-v1.3-Q8_0.gguf PORT=8092 scripts/serve-decider.sh
exec "$HOME/llama.cpp/build/bin/llama-server" \
  -m "${MODEL:-$HOME/user_data/models/pplx-decider-flash-v1.2-Q8_0.gguf}" \
  -ngl 99 -c 8192 -np 1 -b 4096 -ub 4096 --host 127.0.0.1 --port "${PORT:-8092}"
