# Local Decider Flash v1.3 with its own prompt and noncausal attention

llama.cpp's converter gives every Decider the v1 prompt and causal attention; v1.3 needs protocol v4 and
noncausal full-attention layers (harness-spec Changes 2026-12-03). From a plain conversion:

```sh
M=~/user_data/models
~/llama.cpp/.venv-convert/bin/python -I make_template.py $M/pplx-decider-flash-v1.3/chat_template.jinja /tmp/templates.json
~/llama.cpp/.venv-convert/bin/python ~/llama.cpp/gguf-py/gguf/scripts/gguf_new_metadata.py --force \
    --chat-template "$(cat /tmp/templates.json)" $M/pplx-decider-flash-v1.3-Q8_0.gguf $M/v13-v4prompt.gguf
~/llama.cpp/.venv-convert/bin/python -I set_noncausal.py $M/v13-v4prompt.gguf \
    $M/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf ~/llama.cpp && rm $M/v13-v4prompt.gguf
```
