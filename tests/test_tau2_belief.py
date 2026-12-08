"""The τ² belief state (plan §2d step 2): certain facts from tool results, read from the public transcript only."""
import json

from s1pair.envs.tau2_belief import BeliefState

ORDER = {"order_id": "#W4776164", "user_id": "yusuf_rossi_9620", "status": "delivered",
         "items": [{"name": "T-Shirt", "product_id": "9523456873", "item_id": "8349118980",
                    "options": {"color": "blue", "size": "S"}}],
         "payment_history": [{"payment_method_id": "credit_card_9513926"}]}
TURNS = [
    "user: Hi, I want to exchange a shirt from order #W4776164, and maybe #W1111111 too.",
    'assistant: find_user_id_by_name_zip({"first_name": "Yusuf", "last_name": "Rossi", "zip": "19122"})',
    "tool: yusuf_rossi_9620",
    'assistant: get_order_details({"order_id": "#W4776164"})',
    "tool: " + json.dumps(ORDER),
    'assistant: get_product_details({"product_id": "9523456873"})',
    "tool: " + json.dumps({"product_id": "9523456873", "variants": {"1": {"available": True}, "2": {"available": False}}}),
    'assistant: get_order_details({"order_id": "#W9999999"})',
    "tool: Error: order not found",
]


def test_facts_from_tool_results():
    v = BeliefState.from_turns(TURNS).view()
    assert v["identity"] == "verified: yusuf_rossi_9620"
    assert v["orders"]["#W4776164"].startswith("delivered; items 8349118980=T-Shirt blue/S; paid credit_card_9513926")
    assert v["products"] == {"9523456873": "1 available variants"}
    assert v["to_look_up"] == ["#W1111111", "#W9999999"]          # named, not known (the error taught nothing)
    assert 'get_order_details({"order_id": "#W4776164"})' in v["answered"]


def test_a_write_result_updates_the_order():
    done = dict(ORDER, status="exchange requested")
    turns = TURNS + ['assistant: exchange_delivered_order_items({"order_id": "#W4776164"})', "tool: " + json.dumps(done)]
    assert BeliefState.from_turns(turns).view()["orders"]["#W4776164"].startswith("exchange requested")


def test_nothing_before_any_lookup():
    v = BeliefState.from_turns(["user: hello"]).view()
    assert v["identity"] == "unknown" and v["orders"] == {} and v["to_look_up"] == []
