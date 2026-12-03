import copy, gymnasium as gym, minigrid
from minigrid.utils.baby_ai_bot import BabyAIBot
minigrid.register_minigrid_envs()
env = gym.make("BabyAI-MixedTrainLocal-v0")
obs, info = env.reset(seed=7)
u = env.unwrapped
print("mission:", obs["mission"]); print("descriptions:", info.get("descriptions"))
print("actions:", list(u.actions), "max_steps", u.max_steps)
# bot solves?
wins = 0
for seed in range(30):
    obs, info = env.reset(seed=seed); bot = BabyAIBot(u); steps = 0; done = False
    while not done and steps < u.max_steps:
        a = bot.replan(); obs, r, term, trunc, info = env.step(a); steps += 1; done = term or trunc
    wins += r > 0
print("bot wins", wins, "/ 30")
# deepcopy snapshot / restore determinism
obs, info = env.reset(seed=3); snap = copy.deepcopy(u)
seq = [2, 2, 0, 2, 1, 2]
def run(e):
    out = []
    for a in seq:
        o, r, t, tr, i = e.step(a); out.append((tuple(i["descriptions"]), r, t))
    return out
a = run(env); b = run(gym.wrappers.common.PassiveEnvChecker(snap) if False else snap)
print("deepcopy replay identical:", a == b)
