"""τ² retail (sierra-research/tau2-bench, MIT) as an cascode environment (s1-specs/tau2-retail.md).

One episode = one τ² retail task, one trial, played through τ²'s own `AgentGymEnv`: a simulated customer (an LLM
through litellm) on one side, the agent's tool calls against the retail database on the other. One step = one agent
turn: a tool call or a reply.

Seeds: 0-39 are the 40 test tasks (trial 0), 40-79 trial 1, and so on; 1000 + i are the 74 train tasks, i mod 74,
trial i // 74. Calibrate on 1000+, test once on 0-39.

Two handles, as in every cascode environment:
- `Tau2Retail` is the evaluator's: it holds the task (the customer's hidden scenario and the gold actions) and the
  reward τ²'s evaluator computes (`goal_met()`: reward > 0).
- `PublicView` is the decision path's: the transcript so far and the ids seen in it. The τ² `info` dict, which
  carries the task, never leaves this module's evaluator side.

The customer: `CASCODE_TAU2_USER_LLM` (a litellm model, default NIM below; `nvidia_nim/...` reads
NVIDIA_NIM_API_KEY, taken from NVIDIA_API_KEY when unset). `CASCODE_TAU2_USER_MOCK=<text>`: an offline customer that
always says <text> (litellm's mock_response; no network), for tests.
"""
from __future__ import annotations

import copy
import json
from pathlib import Path
import logging
import os
import re
from functools import lru_cache

from ..core import Environment, Observation, Result

ENV_ID = "tau2-retail"
GOAL = "Help the customer who has contacted the retail store, following the store's policy (SKILL.md)."
DEFAULT_USER_LLM = "nvidia_nim/nvidia/nemotron-3.5-super-vl-120b-a12b"
TRAIN_BASE = 1000
# The view is the whole transcript (up to TRANSCRIPT_CHARS). System 1's encoder keeps its tail within the decision
# model's batch (skill config: encoder keep: tail); System 2's packet gets it uncut (controller s2_encoder).
TRANSCRIPT_CHARS = 60000

# Tool -> (risk, params). A param is ("from", candidate kind), ("choices", [...]) or ("s2", max_chars): System 2
# writes it (names, addresses, lists of item ids, free text). Arguments are τ²'s own names.
TOOLS: dict[str, tuple[str, dict]] = {
    "find_user_id_by_email": ("read", {"email": ("from", "email")}),
    "find_user_id_by_name_zip": ("read", {"first_name": ("s2", 60), "last_name": ("s2", 60), "zip": ("s2", 10)}),
    "get_user_details": ("read", {"user_id": ("from", "user_id")}),
    "get_order_details": ("read", {"order_id": ("from", "order_id")}),
    "get_product_details": ("read", {"product_id": ("from", "product_id")}),
    "get_item_details": ("read", {"item_id": ("from", "item_id")}),
    "list_all_product_types": ("read", {}),
    "calculate": ("read", {"expression": ("s2", 200)}),
    "modify_pending_order_payment": ("write", {"order_id": ("from", "order_id"),
                                               "payment_method_id": ("from", "payment_method_id")}),
    "modify_pending_order_address": ("write", {"order_id": ("from", "order_id"), "address1": ("s2", 120),
                                               "address2": ("s2", 120), "city": ("s2", 60), "state": ("s2", 30),
                                               "country": ("s2", 60), "zip": ("s2", 10)}),
    "modify_user_address": ("write", {"user_id": ("from", "user_id"), "address1": ("s2", 120),
                                      "address2": ("s2", 120), "city": ("s2", 60), "state": ("s2", 30),
                                      "country": ("s2", 60), "zip": ("s2", 10)}),
    "modify_pending_order_items": ("write", {"order_id": ("from", "order_id"), "item_ids": ("s2", 400),
                                             "new_item_ids": ("s2", 400),
                                             "payment_method_id": ("from", "payment_method_id")}),
    "cancel_pending_order": ("destructive", {"order_id": ("from", "order_id"),
                                             "reason": ("choices", ["no longer needed", "ordered by mistake"])}),
    "exchange_delivered_order_items": ("destructive", {"order_id": ("from", "order_id"), "item_ids": ("s2", 400),
                                                       "new_item_ids": ("s2", 400),
                                                       "payment_method_id": ("from", "payment_method_id")}),
    "return_delivered_order_items": ("destructive", {"order_id": ("from", "order_id"), "item_ids": ("s2", 400),
                                                     "payment_method_id": ("from", "payment_method_id")}),
    "transfer_to_human_agents": ("write", {"summary": ("s2", 1000)}),
}
RESPOND = "respond"
LIST_PARAMS = {"item_ids", "new_item_ids"}

_PATTERNS = {
    "order_id": re.compile(r"#W\d{7}"),
    "user_id": re.compile(r"\b[a-z]+_[a-z]+_\d{4}\b"),
    "payment_method_id": re.compile(r"\b(?:credit_card|paypal|gift_card)_\d{7}\b"),
    "email": re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.]+\b"),
    "product_id": re.compile(r'"product_id":\s*"(\d{10})"'),
    "ten_digits": re.compile(r"\b\d{10}\b"),
}


CONFIRMED = ('Has the customer, in their latest message, explicitly said yes to this exact {d}, after the agent listed its details (order, items, payment, address)? Answer no if they have not been asked yet, hesitated, or asked for something else.')


ORDER_STATUS = {"cancel_pending_order": "pending", "modify_pending_order_items": "pending",
                "modify_pending_order_address": "pending", "modify_pending_order_payment": "pending",
                "exchange_delivered_order_items": "delivered", "return_delivered_order_items": "delivered"}
ORDER_OK = ("Has the tool output shown that this order is {s} and belongs to the user whose identity was verified? "
            "Answer no if either has not been shown.")


def action_space() -> dict:
    """The skill's actions (system1.yaml `x-cascode.actions` and the sealed map are generated from this)."""
    out = {RESPOND: {"description": "Reply to the customer (ask, confirm, explain). System 2 writes the words.",
                     "risk": "read", "params": {"text": {"author": "s2", "max_chars": 2000,
                                                         "instructions": "Your reply to the customer."}}}}
    for name, (risk, params) in TOOLS.items():
        ps = {}
        for p, (kind, arg) in params.items():
            if kind == "from":
                ps[p] = {"from": arg, "instructions": f"Which {p}?"}
            elif kind == "choices":
                ps[p] = {"choices": list(arg), "instructions": f"Which {p}?"}
            else:
                ps[p] = {"author": "s2", "max_chars": arg,
                         "instructions": f"{p}" + (" (a JSON list of ids)" if p in LIST_PARAMS else "")}
                if p == "address2":
                    ps[p].update(optional=True, default="")
        out[name] = {"description": name.replace("_", " "), "risk": risk, "params": ps}
        if risk in ("write", "destructive") and name != "transfer_to_human_agents":
            # τ² policy: list the details and get an explicit yes before any database write. A belief about
            # the customer's words, asked of System 1 only when it chooses the write (plan §2d)
            out[name]["requires"] = {"confirmed": CONFIRMED.format(d=name.replace("_", " "))}
            if name in ORDER_STATUS:          # a policy rule over certain facts: a graph query can answer it
                out[name]["requires"]["order_ok"] = ORDER_OK.format(s=ORDER_STATUS[name])
    return out


def _quiet() -> None:
    for name in ("tau2", "LiteLLM", "litellm", "httpx"):
        logging.getLogger(name).setLevel(logging.ERROR)
    try:
        from loguru import logger
        logger.remove()
    except Exception:  # noqa: BLE001
        pass


@lru_cache(maxsize=None)
def _tasks(split: str) -> list:
    os.environ.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")
    _quiet()
    from tau2.domains.retail.environment import get_tasks
    return get_tasks(split)


def task_for_seed(seed: int):
    if seed >= TRAIN_BASE:
        tasks = _tasks("train")
        return "train", tasks[(seed - TRAIN_BASE) % len(tasks)], (seed - TRAIN_BASE) // len(tasks)
    tasks = _tasks("test")
    return "test", tasks[seed % len(tasks)], seed // len(tasks)


def gold_actions(seed: int) -> list[tuple[str, dict]]:
    """Evaluator only: the task's gold tool calls."""
    _, task, _ = task_for_seed(seed)
    return [(a.name, dict(a.arguments or {})) for a in (task.evaluation_criteria.actions or [])]


def _user() -> tuple[str, dict]:
    mock = os.environ.get("CASCODE_TAU2_USER_MOCK")
    if mock is not None:
        return "openai/mock", {"mock_response": mock}
    model = os.environ.get("CASCODE_TAU2_USER_LLM", DEFAULT_USER_LLM)
    if model.startswith("nvidia_nim/") and not os.environ.get("NVIDIA_NIM_API_KEY") and os.environ.get("NVIDIA_API_KEY"):
        os.environ["NVIDIA_NIM_API_KEY"] = os.environ["NVIDIA_API_KEY"]
    return model, {"temperature": 0.0}


def harvest(text: str) -> dict[str, list[str]]:
    """Ids the conversation and tool results have shown, by kind, first seen first."""
    def uniq(xs):
        return list(dict.fromkeys(xs))
    products = uniq(_PATTERNS["product_id"].findall(text))
    out = {k: uniq(_PATTERNS[k].findall(text)) for k in ("order_id", "user_id", "payment_method_id", "email")}
    out["product_id"] = products
    out["item_id"] = [x for x in uniq(_PATTERNS["ten_digits"].findall(text)) if x not in products]
    return {k: v for k, v in out.items() if v}


def tool_call(action: str, params: dict) -> str:
    if action == RESPOND:
        return str(params["text"])
    args = {}
    for k, v in params.items():
        if k in LIST_PARAMS and isinstance(v, str):
            try:
                v = json.loads(v)
            except json.JSONDecodeError:
                v = [x.strip() for x in v.strip("[]").replace('"', "").split(",") if x.strip()]
        args[k] = v
    return json.dumps({"name": action, "arguments": args})


DEFAULT_JUDGE = "nvidia_nim/thinkingmachines/inkling-2-small"
EVAL_FAILED = "[harness: τ² did not score this episode]"


def judge_model() -> str:
    """The model τ²'s own judges call (the user, 2026-12-08; tau2-retail Changes 20). τ² pins OpenAI models with no
    key here (NL assertions: gpt-5.4-mini, in 29 of 74 train tasks' reward; communicate: gpt-5.5), so every such
    episode crashed τ²'s scoring and scored 0. CASCODE_TAU2_JUDGE: a litellm model id, default NIM inkling-2-small
    (`nvidia_nim/moonshotai/kimi-k3.1-pro` is K3, slower)."""
    m = os.environ.get("CASCODE_TAU2_JUDGE", DEFAULT_JUDGE)
    if m.startswith("nvidia_nim/") and not os.environ.get("NVIDIA_NIM_API_KEY") and os.environ.get("NVIDIA_API_KEY"):
        os.environ["NVIDIA_NIM_API_KEY"] = os.environ["NVIDIA_API_KEY"]
    return m


def configure_judges():
    """Point τ²'s judges at `judge_model()`: the NL-assertion judge by its module constants (τ² offers no setting),
    the communicate judge by its scoring settings, which are returned for the gym."""
    from tau2.data_model.semantic_communication import CommunicateScoring, SemanticCommunicateSettings
    import tau2.evaluator.evaluator_nl_assertions as nl
    m = judge_model()
    nl.DEFAULT_LLM_NL_ASSERTIONS = m
    nl.DEFAULT_LLM_NL_ASSERTIONS_ARGS = {"temperature": 0.0, "response_format": {"type": "json_object"}}
    return CommunicateScoring(judge=SemanticCommunicateSettings(model=m, model_args={"temperature": 0.0}))


def _has_simulation(info) -> bool:
    try:
        return bool(json.loads((info or {}).get("simulation_run") or "{}"))
    except (TypeError, ValueError):
        return False


class Tau2Retail(Environment):
    def __init__(self, seed: int):
        self.seed = seed
        self.split, self.task, self.trial = task_for_seed(seed)
        self.goal = GOAL
        self._gym = None
        self._turns: list[str] = []
        self._terminal = False
        self._reward = 0.0
        self._since_customer: set[str] = set()
        self._customer_beliefs: dict[str, tuple[float, int]] = {}

    def remember(self, beliefs: dict[str, float]) -> None:
        """Precondition answers (P(yes)) from System 1, kept with the customer message they were about."""
        said = sum(t.startswith("user:") for t in self._turns)
        for k, p in beliefs.items():
            self._customer_beliefs[k] = (float(p), said)

    def _beliefs_about_customer(self) -> dict:
        said = sum(t.startswith("user:") for t in self._turns)
        out = {}
        for k, (p, at) in self._customer_beliefs.items():
            action, _, name = k.partition("__requires__")
            out[f"{name}: {action}"] = {"p_yes": round(p, 3),
                                        "about": "the latest customer message" if at == said
                                        else f"an earlier customer message ({said - at} since)"}
        return out

    def reset(self, goal: str | None = None) -> None:
        os.environ.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")
        _quiet()
        from tau2.gym.gym_agent import AgentGymEnv
        model, args = _user()
        self._gym = AgentGymEnv(domain="retail", task_id=self.task.id, user_llm=model, user_llm_args=args,
                                max_steps=200, communicate_scoring=configure_judges())
        obs, _info = self._gym.reset(seed=self.seed)       # _info carries the task: it stays here
        self._turns, self._terminal, self._reward = [obs] if obs else [], False, 0.0
        self._since_customer: set[str] = set()
        self._customer_beliefs = {}

    def _text(self) -> str:
        text = "\n".join(self._turns)
        return text if len(text) <= TRANSCRIPT_CHARS else "…" + text[-TRANSCRIPT_CHARS:]

    def raw(self) -> dict:
        full = "\n".join(self._turns)
        last = self._turns[-1].split(":", 1)[0] if self._turns else ""
        fields = {"turns": len(self._turns), "last_from": last}
        if os.environ.get("CASCODE_TAU2_BELIEF") == "1":     # plan §2d belief state (off by default, for comparison)
            from .tau2_belief import BeliefState
            fields["belief"] = BeliefState.from_turns(self._turns).view()
            fields["belief"]["customer"] = self._beliefs_about_customer()   # uncertain: from System 1's answers
        return {"text": self._text(), "fields": fields,
                "candidates": harvest(full), "terminal": self._terminal}

    def observe(self) -> Observation:
        r = self.raw()
        return Observation(text=r["text"], fields=r["fields"], candidates=r["candidates"], terminal=r["terminal"])

    def execute(self, action: str, params: dict) -> Result:
        if self._gym is None:
            self.reset()
        call = tool_call(action, params)
        if action != RESPOND and call in self._since_customer:     # nothing new can come of it
            note = (f"harness: {action} was already called with these arguments since the customer's last message; "
                    "its result is above.")
            self._turns.append(note)                                # visible, so the next decision sees it
            return Result(ok=False, text=note)
        self._since_customer.add(call)
        self._turns.append("assistant: " + (call if action == RESPOND else
                                            f"{action}({json.dumps(json.loads(call)['arguments'])})"))
        obs, reward, terminated, _trunc, _info = self._gym.step(call)
        if obs:
            self._turns.append(obs)
            if "user:" in obs:
                self._since_customer = set()
        self._terminal, self._reward = bool(terminated), float(reward or 0.0) if terminated else 0.0
        if self._terminal and os.environ.get("CASCODE_TAU2_SIMS"):
            self._save_simulation(_info)
        if self._terminal and not _has_simulation(_info):    # τ² ended but could not score: say so, never silently 0
            obs = EVAL_FAILED + "\n" + (obs or "")             # first, so the 500-character result keeps it
        ok = not (obs or "").startswith(("tool: Error", "Invalid action"))
        return Result(ok=ok, text=(obs or "")[:500], terminal=self._terminal)

    def _save_simulation(self, info: dict) -> None:
        """For an outside scorer (Morphogen's τ² cell): τ²'s own record of the conversation, without its reward,
        to `$CASCODE_TAU2_SIMS/<seed>.json`. The scorer replays it in τ²'s evaluator against the task it alone looks
        up; nothing on the decision path reads this file."""
        try:
            sim = json.loads(info.get("simulation_run") or "{}")
        except (TypeError, ValueError):
            return
        if not sim:
            return
        sim.pop("reward_info", None)
        d = Path(os.environ["CASCODE_TAU2_SIMS"])
        d.mkdir(parents=True, exist_ok=True)
        (d / f"{self.seed}.json").write_text(json.dumps({"seed": self.seed, "split": self.split,
                                                         "task_id": self.task.id, "simulation": sim}))

    def facts(self) -> dict:
        """This step's certain facts (tool results) for a graph answer source (bindings/graph_first.py)."""
        from .tau2_belief import BeliefState
        return BeliefState.from_turns(self._turns).facts()

    def customer_said_yes(self) -> bool:
        """A plain, unhedged yes to the agent's confirmation request, for the `confirmed` precondition rule
        (envs/tau2_confirm.py; on with CASCODE_TAU2_CONFIRM_RULE=1). False means "not settled", never "no"."""
        if os.environ.get("CASCODE_TAU2_CONFIRM_RULE") != "1":
            return False
        from .tau2_confirm import explicit_yes
        return explicit_yes(self._turns)

    def propose(self) -> tuple[str, dict, str] | None:
        """The lookup with the highest information gain, when the belief state is on (plan §2d step 3)."""
        if os.environ.get("CASCODE_TAU2_BELIEF") != "1" or self._terminal:
            return None
        from .tau2_belief import BeliefState
        return BeliefState.from_turns(self._turns).best()

    # evaluator only
    def goal_met(self) -> bool:
        return self._terminal and self._reward > 0

    def reward_total(self) -> float:
        return self._reward


class PublicView(Environment):
    def __init__(self, env: Tau2Retail):
        self._env = env
        self.goal, self.env_id = env.goal, ENV_ID

    def reset(self, goal: str | None = None) -> None:
        self._env.reset(goal)

    def observe(self) -> Observation:
        return self._env.observe()

    def execute(self, action: str, params: dict) -> Result:
        return self._env.execute(action, params)

    def raw(self) -> dict:
        return copy.deepcopy(self._env.raw())

    def propose(self):
        return self._env.propose()

    def remember(self, beliefs: dict) -> None:
        self._env.remember(beliefs)

    def facts(self) -> dict:
        return self._env.facts()

    def customer_said_yes(self) -> bool:
        return self._env.customer_said_yes()
