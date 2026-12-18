"""A stand-in for the Claude Messages API, for tests and local screenshots.

It answers POST /v1/messages with canned answers that fit each Platewise
request's schema, chosen from the system prompt. Nothing leaves the machine.

    python -m devtools.fake_claude --port 8799

Then run the server with PLATEWISE_UPSTREAM_URL=http://127.0.0.1:8799 and any
placeholder ANTHROPIC_API_KEY. POST /__scenario {"drink": "none"} switches the
drink answer to "no drink" ("error" makes the next requests fail as overloaded);
{"delay": 4} slows every answer down, for catching the "Reading…" screens.
"""

from __future__ import annotations

import argparse
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MEAL = {
    "is_food": True,
    "dish_name": "Salmon, rice and broccoli",
    "summary": "Grilled salmon fillet with steamed white rice, broccoli and a lemon wedge.",
    "confidence": "medium",
    "portion_notes": "Sized from the plate, taken as about 27 cm across.",
    "items": [
        {"name": "grilled salmon fillet", "grams": 150, "drink_kind": "none", "visibility": "visible", "confidence": "high", "note": "",
         "per_100g": {"kcal": 206, "protein_g": 22, "carbs_g": 0, "fat_g": 12.4, "fiber_g": 0, "sugar_g": 0, "sodium_mg": 61,
                      "saturated_fat_g": 2.5, "monounsaturated_fat_g": 4.4, "polyunsaturated_fat_g": 4.5, "cholesterol_mg": 63,
                      "potassium_mg": 384, "calcium_mg": 15, "iron_mg": 0.3, "magnesium_mg": 30, "zinc_mg": 0.4, "vitamin_a_mcg": 50,
                      "vitamin_c_mg": 0, "vitamin_d_mcg": 11, "vitamin_b12_mcg": 3, "folate_mcg": 26, "caffeine_mg": 0, "water_ml": 0, "alcohol_g": 0}},
        {"name": "steamed white rice", "grams": 180, "drink_kind": "none", "visibility": "visible", "confidence": "medium", "note": "",
         "per_100g": {"kcal": 130, "protein_g": 2.7, "carbs_g": 28.2, "fat_g": 0.3, "fiber_g": 0.4, "sugar_g": 0.1, "sodium_mg": 1,
                      "saturated_fat_g": 0.1, "monounsaturated_fat_g": 0.1, "polyunsaturated_fat_g": 0.1, "cholesterol_mg": 0,
                      "potassium_mg": 35, "calcium_mg": 10, "iron_mg": 0.2, "magnesium_mg": 12, "zinc_mg": 0.5, "vitamin_a_mcg": 0,
                      "vitamin_c_mg": 0, "vitamin_d_mcg": 0, "vitamin_b12_mcg": 0, "folate_mcg": 3, "caffeine_mg": 0, "water_ml": 0, "alcohol_g": 0}},
        {"name": "steamed broccoli", "grams": 90, "drink_kind": "none", "visibility": "visible", "confidence": "high", "note": "",
         "per_100g": {"kcal": 35, "protein_g": 2.4, "carbs_g": 7.2, "fat_g": 0.4, "fiber_g": 3.3, "sugar_g": 1.4, "sodium_mg": 41,
                      "saturated_fat_g": 0.1, "monounsaturated_fat_g": 0, "polyunsaturated_fat_g": 0.2, "cholesterol_mg": 0,
                      "potassium_mg": 293, "calcium_mg": 40, "iron_mg": 0.7, "magnesium_mg": 21, "zinc_mg": 0.5, "vitamin_a_mcg": 77,
                      "vitamin_c_mg": 65, "vitamin_d_mcg": 0, "vitamin_b12_mcg": 0, "folate_mcg": 108, "caffeine_mg": 0, "water_ml": 0, "alcohol_g": 0}},
    ],
}
ASSESSMENT = {
    "rating": "healthy",
    "headline": "A balanced plate: plenty of protein and healthy fats, with a moderate amount of rice.",
    "positives": ["About 38 g of protein, mostly from the salmon", "Broccoli adds fibre and vitamin C"],
    "concerns": ["White rice is the main source of calories after the salmon"],
    "suggestions": ["Swap half the rice for more broccoli", "Go easy on any soy sauce"],
}
DRINK = {"is_drink": True, "name": "Iced latte", "drink": "latte", "sugar_free": False, "container": "glass", "volume_ml": 350,
         "confidence": "medium", "note": "A tall glass, about three-quarters liquid and the rest ice."}
NO_DRINK = {"is_drink": False, "name": "", "drink": "other", "sugar_free": False, "container": "other", "volume_ml": 0,
            "confidence": "high", "note": "The photo shows a plate of food, not a drink."}

STATE = {"drink": "latte", "error": False, "delay": 0.0}
LOCK = threading.Lock()
#: Requests received, for tests: method, path, headers, body.
RECEIVED: list[dict] = []


def answer_for(body: dict) -> dict:
    system = body.get("system", "")
    if "read drink photos" in system:
        return NO_DRINK if STATE["drink"] == "none" else DRINK
    if "restaurant menu" in system:
        text = body["messages"][0]["content"][-1]["text"]
        lines = [line.split(": ", 1) for line in text.splitlines()[1:] if ": " in line]
        dishes = [{"line": int(n), "name": t.rsplit(" ", 1)[0].strip() or t, "description": f"A classic {t.rsplit(' ', 1)[0].lower()}.", "photo_search": ""}
                  for n, t in lines if any(c.isdigit() for c in t) and int(n) > 0][:8]
        return {"dishes": dishes}
    result = dict(MEAL)
    if "fill in assessment" in system:
        result["assessment"] = ASSESSMENT
    return result


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):  # quiet
        pass

    def _send(self, status: int, payload: dict, headers: dict | None = None):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("request-id", "req_fake_0001")
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        length = int(self.headers.get("content-length", "0"))
        body = json.loads(self.rfile.read(length) or b"{}")
        if self.path == "/__scenario":
            with LOCK:
                STATE.update(body)
            return self._send(200, dict(STATE))
        with LOCK:
            RECEIVED.append({"path": self.path, "headers": {k.lower(): v for k, v in self.headers.items()}, "body": body})
            state = dict(STATE)
        if state["delay"]:
            time.sleep(float(state["delay"]))
        if not self.path.startswith("/v1/messages"):
            return self._send(404, {"type": "error", "error": {"type": "not_found_error", "message": "Not found"}})
        if state["error"]:
            return self._send(529, {"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}}, {"x-should-retry": "false"})
        text = json.dumps(answer_for(body))
        self._send(200, {
            "id": "msg_fake", "type": "message", "role": "assistant", "model": body.get("model", "claude-opus-5-5"),
            "content": [{"type": "text", "text": text}], "stop_reason": "end_turn", "stop_sequence": None,
            "usage": {"input_tokens": 10, "output_tokens": 10},
        })


def serve(port: int) -> ThreadingHTTPServer:
    return ThreadingHTTPServer(("127.0.0.1", port), Handler)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8799)
    args = parser.parse_args()
    print(f"Fake Claude on http://127.0.0.1:{args.port}")
    serve(args.port).serve_forever()
