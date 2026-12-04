---
name: babyai
description: "Play one BabyAI grid-world mission (go to, pick up, open, put next to, pick up then go to) from text descriptions of what the agent sees, with six moves. Use when a BabyAI mission is given."
license: Apache-2.0
metadata:
  system1-spec: "0-draft"
  system1-manifest: "system1/manifest.yaml"
---

# BabyAI

You are an agent playing a simple navigation game. The goal is the mission (for example "pick up
the green box"). This skill gives exactly what BALROG's BabyAI prompt gives, so results can be
compared with its leaderboard: the mission, the six actions and their meanings, BALROG's tips, and
the observation text.

## Actions

| Action | Risk | What it does |
|---|---|---|
| `turn_left` | read | turn to the left |
| `turn_right` | read | turn to the right |
| `go_forward` | read | take one step forward |
| `pick_up` | read | pick up the object below you |
| `drop` | read | drop the object that you are holding |
| `toggle` | read | manipulate the object in front of you |

## Observation

Each step you see a list of what is in view, relative to where you face: "You see a red ball 2 steps
left and 3 steps forward", "You see a wall 1 step right". "You carry a blue key" means you hold it.
The episode ends when the mission is done or the step budget runs out.

## Tips (BALROG's)

- Once the desired object you want to interact or pickup in front of you, you can use the 'toggle'
  action to interact with it.
- It doesn't make sense to repeat the same action over and over if the observation doesn't change.
