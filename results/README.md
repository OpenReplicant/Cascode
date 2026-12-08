# Results

Small result files of each finished run, copied from `runs/` (gitignored) by `scripts/collect_results.py`. Traces stay in `runs/`. How to rerun a result: `REPRODUCE.md`.

| Run | Environment | Arm | System 1 | System 2 | Success | Commit |
|---|---|---|---|---|---|---|
| `calibrations` | | | | | see `order-desk-flash13-v4-old-layout.json` | |
| `dev-flash12-200` | order-desk | s1_only | local/pplx-decider-flash-v1.2-Q8_0.gguf |  | 158/200 | before provenance |
| `dev-flash13-200` | order-desk | s1_only | local/pplx-decider-flash-v1.3-Q8_0.gguf |  | 166/200 | before provenance |
| `dev-flash13v4-200` | order-desk | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 200/200 | before provenance |
| `dev-flash13v4-std` | order-desk | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 200/200 | 156cc79 |
| `fronts` | | | | | see `pet-spacy.json` | |
| `live-s1-20` | order-desk | s1_only | nvidia/nemotron-3-ultra-550b-a55b:free |  | 19/20 | before provenance |
| `live-s2-20` | order-desk | s2_only |  | nvidia/nemotron-3.5-super-vl:free | 17/20 | before provenance |
| `m4-pilot-flash13-haiku` | | | | | see `curve.csv`, `report.json`, `report.md` | |
| `m9-babyai-flash-dev` | babyai | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 12/200 | before provenance |
| `m9-babyai-flash-dev-agent-may-stop` | babyai | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 17/200 | before provenance |
| `m9-babyai-flash-dev-finish-in-instructions` | babyai | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 15/200 | before provenance |
| `m9-babyai-flash-test` | babyai | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 6/50 | before provenance |
| `m9-babyai-haiku-clean-test-agent-may-stop` | babyai | s2_only |  | claude-code/haiku | 39/50 | before provenance |
| `m9-babyai-haiku-nothink-test` | babyai | s2_only |  | claude-code/haiku | 47/50 | before provenance |
| `m9-babyai-haiku-test` | babyai | s2_only |  | claude-code/haiku | 46/50 | before provenance |
| `m9-babyai-haiku-thinking-test` | babyai | s2_only |  | claude-code/haiku+thinking | 47/50 | before provenance |
| `m9-babyai-pair_hint-flash-haiku-nothink-test` | babyai | pair_hint | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf | claude-code/haiku | 13/50 | before provenance |
| `m9-babyai-pair_hint-flash-haiku-nothink-test-repair` | babyai | pair_hint | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf | claude-code/haiku | 15/50 | before provenance |
| `m9-babyai-pair_hint-flash-haiku-thinking-test` | babyai | pair_hint | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf | claude-code/haiku+thinking | 11/50 | before provenance |
| `m9-babyai-pair_step-flash-haiku-nothink-test` | babyai | pair_step | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf | claude-code/haiku | 27/50 | before provenance |
| `m9-babyai-pair_step-flash-haiku-thinking-test` | babyai | pair_step | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf | claude-code/haiku+thinking | 29/50 | before provenance |
| `m9-balrog-faithful-haiku` | babyai (BALROG's own agent loop) |  |  |  | 83.3% progress | before provenance |
| `pair-local-haiku-12` | order-desk | pair_step | http://127.0.0.1:8091 | claude-code/haiku | 12/12 | before provenance |
| `pet-calibration` | | | | | see `dev-ceiling.json`, `dev-headline.json` | |
| `pet-dev-ceiling-flash` | doclabel | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 958/1169 | before provenance |
| `pet-dev-headline-flash` | doclabel | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 262/364 | before provenance |
| `pet-spacy-test-s2-nim-nemotron-vl` | doclabel | s2_only |  | nim/nvidia/nemotron-3.5-super-vl-120b-a12b | 626/951 | before provenance |
| `pet-test-ceiling-flash` | doclabel | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 445/617 | before provenance |
| `pet-test-headline-flash` | doclabel | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 128/206 | before provenance |
| `progress-proxy-babyai` | | | | | see `report.json` | |
| `s1-decider-100` | order-desk | s1_only | perplexity/pplx-decider-v1.3:free |  | 100/100 | before provenance |
| `s1-flash-100` | order-desk | s1_only | perplexity/pplx-decider-flash-v1.3:free |  | 97/100 | before provenance |
| `s1-local-12` | order-desk | s1_only | http://127.0.0.1:8091 |  | 0/12 | before provenance |
| `s1-localflash12-100` | order-desk | s1_only | http://127.0.0.1:8092 |  | 80/100 | before provenance |
| `s1-localflash13-100` | order-desk | s1_only | local/pplx-decider-flash-v1.3-Q8_0.gguf |  | 86/100 | before provenance |
| `s1-localflash13v4-100` | order-desk | s1_only | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf |  | 100/100 | before provenance |
| `s2-artifacts-pet` | | | | | see `report.json` | |
| `s2-artifacts-pet-graded` | | | | | see `report.json` | |
| `s2-haiku-5` | order-desk | s2_only |  | claude-code/haiku | 5/5 | before provenance |
| `s2-questions-pet` | | | | | see `report.json` | |
| `s2-vl-100` | order-desk | s2_only |  | nvidia/nemotron-3.5-super-vl:free | 76/100 | before provenance |
| `span-classifier-pet` | | | | | see `report.json` | |
| `span-classifier-pet-nomic` | | | | | see `report.json` | |
| `span-classifier-pet-noscores` | | | | | see `report.json` | |
| `t2-pair-flash-belief-train74` | tau2-retail | pair_step | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf | nim/nvidia/nemotron-3.5-super-vl-120b-a12b | 32/74 | 2d43327 |
| `t2-pair-flash-precond-train74` | tau2-retail | pair_step | local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf | nim/nvidia/nemotron-3.5-super-vl-120b-a12b | 34/74 | 09118fc (dirty) |
| `test-flash12-cal` | order-desk | s1_only | local/pplx-decider-flash-v1.2-Q8_0.gguf |  | 78/100 | before provenance |
