# Experiment: s1_only, s2_only, pair_step, pair_hint over 50 seeds (0-49)

| arm | ε | success (95% CI) | cost/ep mean (median) $ | wall s/ep | handoffs/ep | S2 calls/ep | escalation | confident errors | s2_invalid |
|---|---|---|---|---|---|---|---|---|---|
| s1_only | 0.005 | 0.60 (0.46-0.74) | 0.000102 (0.000059) | 2.73 | 0.70 | 0.00 | 0.30 | 0 | 0.00 |
| s2_only | 0.005 | 1.00 (1.00-1.00) | 0.004378 (0.001486) | 8.56 | 3.06 | 3.06 | 0.00 | 0 | 0.00 |
| pair_step | 0.005 | 1.00 (1.00-1.00) | 0.004151 (0.001620) | 11.79 | 2.34 | 2.34 | 0.24 | 0 | 0.00 |
| pair_hint | 0.005 | 0.48 (0.34-0.62) | 0.009638 (0.009989) | 28.40 | 5.12 | 5.12 | 0.34 | 0 | 0.24 |
| s1_only | 0.01 | 0.94 (0.86-1.00) | 0.000163 (0.000059) | 4.37 | 0.36 | 0.00 | 0.30 | 0 | 0.00 |
| s2_only | 0.01 | 1.00 (1.00-1.00) | 0.004378 (0.001486) | 8.56 | 3.06 | 3.06 | 0.00 | 0 | 0.00 |
| pair_step | 0.01 | 1.00 (1.00-1.00) | 0.000749 (0.000338) | 5.27 | 0.40 | 0.40 | 0.24 | 0 | 0.00 |
| pair_hint | 0.01 | 0.90 (0.80-0.98) | 0.003786 (0.000338) | 13.33 | 2.24 | 2.24 | 0.28 | 0 | 0.00 |
| s1_only | 0.03 | 0.88 (0.78-0.96) | 0.000171 (0.000059) | 4.65 | 0.36 | 0.00 | 0.30 | 11 | 0.00 |
| s2_only | 0.03 | 1.00 (1.00-1.00) | 0.004378 (0.001486) | 8.56 | 3.06 | 3.06 | 0.00 | 0 | 0.00 |
| pair_step | 0.03 | 0.94 (0.86-1.00) | 0.000757 (0.000338) | 5.54 | 0.40 | 0.40 | 0.30 | 11 | 0.00 |
| pair_hint | 0.03 | 0.86 (0.76-0.94) | 0.003483 (0.000338) | 12.37 | 2.00 | 2.00 | 0.30 | 11 | 0.02 |

McNemar (exact, paired by seed) on success:

| ε | a | b | a only | b only | p |
|---|---|---|---|---|---|
| 0.005 | pair_step | s1_only | 20 | 0 | 0.0000 |
| 0.005 | pair_step | s2_only | 0 | 0 | 1.0000 |
| 0.005 | pair_hint | s1_only | 0 | 6 | 0.0312 |
| 0.005 | pair_hint | s2_only | 0 | 26 | 0.0000 |
| 0.01 | pair_step | s1_only | 3 | 0 | 0.2500 |
| 0.01 | pair_step | s2_only | 0 | 0 | 1.0000 |
| 0.01 | pair_hint | s1_only | 3 | 5 | 0.7266 |
| 0.01 | pair_hint | s2_only | 0 | 5 | 0.0625 |
| 0.03 | pair_step | s1_only | 3 | 0 | 0.2500 |
| 0.03 | pair_step | s2_only | 0 | 3 | 0.2500 |
| 0.03 | pair_hint | s1_only | 3 | 4 | 1.0000 |
| 0.03 | pair_hint | s2_only | 0 | 7 | 0.0156 |

Calibrated thresholds per point (risk levels without one use the host threshold):

- ε 0.005: score `p_choice`; write 1.01 (coverage 0.00); labels {'destructive': 173, 'read': 26, 'write': 496}
- ε 0.01: score `p_choice`; write 1 (coverage 0.95); labels {'destructive': 173, 'read': 26, 'write': 496}
- ε 0.03: score `p_choice`; write 0.833333 (coverage 1.00); labels {'destructive': 173, 'read': 26, 'write': 496}
