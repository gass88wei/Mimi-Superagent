"""Synthetic Pillow probe. Run from repository root:
python3 -m tools.realtime.vision_probe
python3 -m unittest tools.realtime.test_vision_probe
python3 -m tools.realtime.vision_probe --live --route both --rounds 2

Live requires httpx, one hidden key line (TTY or stdin) and (for proxy/both) HTTPS_PROXY.
Each route/round costs up to twelve generations and two temporary uploads.
A1-4 Chat PNG/JPEG/WebP/low PNG, A5-6 Responses PNG/low PNG.
A7-8 Chat/Responses file (first and reuse each), A9-10 Chat/Responses multi.
Cold/warm describe fresh/shared inference clients, not guaranteed socket reuse.
Uploads use a separate client. Times are monotonic seconds per sample. elapsed
includes cleanup on reuse, pair_elapsed covers both file calls and deletion.
Files references are experimental, unverified remotely.
A failed upload without a usable ID or failed cleanup may leave a remote file.
"""
import argparse
import base64
import json
import os
import re
import getpass
import sys
from io import BytesIO
from time import monotonic as now

from PIL import Image


def synthetic(fmt):
    image = Image.new("RGB", (320, 240), "white")
    image.paste("red", (120, 80, 200, 160))
    buf = BytesIO()
    image.save(buf, format=fmt)
    return buf.getvalue()


IMAGES = {fmt: synthetic(fmt) for fmt in ("png", "jpeg", "webp")}
PNG = IMAGES["png"]
PROMPT = ('Click the center of the red square in the first 320x240 image. '
          'Return only {"op":"click","x":integer,"y":integer} in pixel coordinates.')
ARMS = {
    True: ((1, "inline"), (2, "jpeg"), (3, "webp"), (4, "low"), (9, "multi"),
           (7, "first"), (7, "reuse")),
    False: ((5, "inline"), (6, "low"), (10, "multi"), (8, "first"), (8, "reuse")),
}
EXPIRY = {"purpose": "user_data", "expires_after[anchor]": "created_at",
          "expires_after[seconds]": "3600"}


def image_format(mode):
    return mode if mode in IMAGES else "png"


def payload(chat, mode, fid):
    fmt = image_format(mode)
    uri = f"data:image/{fmt};base64," + base64.b64encode(IMAGES[fmt]).decode() if not fid else None
    parts = [dict(type="text" if chat else "input_text", text=PROMPT)]
    detail = {"detail": "low"} if mode == "low" else {}
    if chat:
        image = (dict(type="file", file_id=fid) if fid else
                 dict(type="image_url", image_url=dict(url=uri, **detail)))
    else:
        ref = {"file_id": fid} if fid else {"image_url": uri}
        image = dict(type="input_image", **ref, **detail)
    parts.extend([image] * (2 if mode == "multi" else 1))
    messages = [dict(role="user", content=parts)]
    common = dict(model="deepseek-flash", stream=True)
    if chat:
        return dict(common, messages=messages, max_tokens=256,
                    stream_options={"include_usage": True}, thinking={"type": "disabled"})
    return dict(common, input=messages, max_output_tokens=256)


def valid(text):
    def unique(pairs):
        if len(dict(pairs)) != len(pairs):
            raise ValueError
        return dict(pairs)

    try:
        obj = json.loads(text, object_pairs_hook=unique)
    except ValueError:
        return False
    return (type(obj) is dict and obj.keys() == {"op", "x", "y"}
            and obj["op"] == "click" and type(obj["x"]) is type(obj["y"]) is int
            and 120 <= obj["x"] < 200 and 80 <= obj["y"] < 160)


def usage(row, values):
    for key, value in values.items():
        if key in ("input_tokens_details", "output_tokens_details",
                   "prompt_tokens_details", "completion_tokens_details") and isinstance(value, dict):
            usage(row, value)
        elif key in ("prompt_tokens", "completion_tokens", "total_tokens", "input_tokens",
                     "output_tokens", "cached_tokens", "reasoning_tokens", "image_tokens",
                     "prompt_cache_hit_tokens", "prompt_cache_miss_tokens") and type(value) is int:
            row[{"input_tokens": "prompt_tokens", "output_tokens": "completion_tokens",
                 "cached_tokens": "prompt_cache_hit_tokens"}.get(key, key)] = value
            row.setdefault("usage_at", now())


def infer(client, chat, body, row):
    text = ""
    completed = False
    path = "/chat/completions" if chat else "/responses"
    row["request"] = now()
    with client.stream("POST", path, json=body, headers={"Accept": "text/event-stream"}) as resp:
        row.update(headers=now(), status=resp.status_code)
        resp.raise_for_status()
        for line in resp.iter_lines():
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if data == "[DONE]":
                completed |= chat
                break
            event = json.loads(data)
            kind = event.get("type")
            if "error" in event or kind in ("response.failed", "error", "response.incomplete"):
                raise ValueError
            usage(row, event.get("usage") or (event.get("response") or {}).get("usage") or {})
            delta = ""
            if chat and event.get("choices"):
                choice = event["choices"][0]
                if choice.get("finish_reason") not in (None, "stop"):
                    raise ValueError
                delta = choice.get("delta", {}).get("content")
            elif not chat and kind == "response.output_text.delta":
                delta = event["delta"]
            elif not chat and kind == "response.completed":
                completed = True
            if delta:
                row.setdefault("first_token", now())
                text += delta
                if valid(text):
                    row.setdefault("parsed", now())
    row["stream_end"] = now()
    if not completed or not valid(text):
        raise ValueError
    row["ok"] = True


def suite(factory, chat, route, iteration):
    rows = []
    for i, (number, mode) in enumerate(ARMS[chat]):
        fmt = image_format(mode)
        rows.append(dict(case=f"A{number}", mode=mode,
                         api="chat" if chat else "responses", route=route, round=iteration,
                         client="cold" if i == 0 or mode == "first" else "warm", format=fmt,
                         image_bytes=len(IMAGES[fmt]) * (2 if mode == "multi" else 1),
                         ok=False))

    def run(client, row, fid=None):
        row.setdefault("start", now())
        try:
            infer(client, chat, payload(chat, row["mode"], fid), row)
        except Exception:
            row["error"] = "inference"
        finally:
            row["end"] = now()

    with factory() as client:
        for row in rows[:-2]:
            run(client, row)
    first, reuse = rows[-2:]
    with factory() as files, factory() as client:
        fid = None
        first["start"] = now()
        try:
            response = files.post("/files", data=EXPIRY,
                                  files={"file": ("square.png", PNG, "image/png")})
            first["upload_status"] = response.status_code
            response.raise_for_status()
            candidate = response.json()["id"]
            if not re.fullmatch(r"[A-Za-z0-9_-]+", candidate):
                raise ValueError
            fid = candidate
            first["upload_end"] = now()
            run(client, first, fid)
            run(client, reuse, fid)
        except Exception:
            first.update(error="upload", end=now())
            reuse["error"] = "skipped"
        finally:
            if fid:
                reuse["cleanup_start"] = now()
                try:
                    result = files.delete("/files/" + fid)
                    reuse["cleanup_status"] = result.status_code
                    result.raise_for_status()
                    if result.status_code != 204 and result.json().get("deleted") is not True:
                        raise ValueError
                except Exception:
                    reuse["cleanup_error"] = True
                reuse["end"] = now()
                reuse["cleanup_seconds"] = reuse["end"] - reuse["cleanup_start"]
                reuse["pair_elapsed"] = reuse["end"] - first["start"]
    for row in rows:
        if "end" in row:
            row["elapsed"] = row["end"] - row["start"]
        for key, name in (("first_token", "ttft"), ("parsed", "action_seconds")):
            if key in row:
                row[name] = row[key] - row["request"]
                row["inclusive_" + name] = row[key] - row["start"]
        if "upload_end" in row:
            row["upload_seconds"] = row["upload_end"] - row["start"]
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--route", choices=["direct", "proxy", "both"], default="direct")
    parser.add_argument("--rounds", type=int, default=1)
    args = parser.parse_args()
    routes = ["direct", "proxy"] if args.route == "both" else [args.route]
    if args.rounds < 1:
        parser.error("positive rounds required")
    if not args.live:
        print(json.dumps({"offline": True, "image_bytes": len(PNG),
                          "cases": [f"A{n}/{mode}" for arms in ARMS.values() for n, mode in arms],
                          "max_generations": 12 * len(routes) * args.rounds,
                          "uploads": 2 * len(routes) * args.rounds,
                          "max_output_tokens": 3072 * len(routes) * args.rounds}))
        return 0
    proxy = os.getenv("HTTPS_PROXY")
    if "proxy" in routes and not proxy:
        parser.error("missing HTTPS_PROXY")
    key = getpass.getpass() if sys.stdin.isatty() else sys.stdin.readline().rstrip("\r\n")
    if not 1 <= len(key) <= 512 or not all(33 <= ord(c) <= 126 for c in key):
        parser.error("invalid key")
    import httpx

    failed = False
    for iteration in range(1, args.rounds + 1):
        for route in routes:
            def factory():
                return httpx.Client(base_url="https://api.deepseek.com", trust_env=False,
                                    proxy=proxy if route == "proxy" else None, timeout=45,
                                    headers={"Authorization": "Bearer " + key})

            for chat in (True, False):
                try:
                    for row in suite(factory, chat, route, iteration):
                        print(json.dumps(row), flush=True)
                        failed |= not row["ok"] or bool(row.get("cleanup_error"))
                except Exception:
                    for number, mode in ARMS[chat]:
                        print(json.dumps(dict(case=f"A{number}", mode=mode, route=route,
                                              api="chat" if chat else "responses",
                                              round=iteration, error="client", ok=False)), flush=True)
                    failed = True
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
