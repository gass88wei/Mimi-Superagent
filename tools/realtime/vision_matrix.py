"""Offline plan by default. From repo root with Python 3.11+:

PYTHONPATH=backend:. python3 -m tools.realtime.vision_matrix --rounds 10 \
  --arm POLICY=full --arm POLICY=hybrid,EDGE=640,FORMAT=jpeg,QUALITY=85

For live paid trials append --execute --app /absolute/Mimi --target
/absolute/MimiTarget --out /new/path and supply one key line on stdin, or add --key-lease for Mimi’s local Keychain lease.
Each arm runs once per seed, rotating the first arm. The board owns the scoring window.
Stop on failure, never retry takeover.
"""
import argparse
import asyncio
import getpass
import json
import sys
from pathlib import Path

from .native_trials import run_trials

OPTIONS = {
    "FPS": "native adaptive",
    "BUFFER": "copy pool retain",
    "POLICY": "full focus hybrid temporal adaptive",
    "FORMAT": "png jpeg webp gif",
    "PREENCODE": "0 1",
    "API": "chat responses",
    "DETAIL": "auto low original",
    "TOKENS": "32 64 128 256",
    "GRAMMAR": "json compact short",
    "STREAM": "0 1",
}


def arm(spec):
    env = {}
    for item in spec.split(","):
        name, _, value = item.partition("=")
        key = "MIMI_RT_" + name
        valid = value in OPTIONS.get(name, "").split()
        if name == "FPS" and value.isascii() and value.isdecimal():
            valid = str(int(value)) == value and 0 < int(value) <= 2**31 - 1
        if name in ("EDGE", "QUALITY") and value.isascii() and value.isdecimal():
            n = int(value)
            valid = str(n) == value and (
                n >= 0 if name == "EDGE" else 1 <= n <= 100
            )
        if not valid or key in env:
            raise argparse.ArgumentTypeError("invalid or duplicate matrix option")
        env[key] = value
    return env


def plan(arms, rounds, seed):
    if not 2 <= len(arms) <= 8 or not 1 <= rounds <= 10:
        raise ValueError("expected 2..8 arms and 1..10 rounds")
    if not 0 <= seed <= 2**64 - rounds:
        raise ValueError("seed range exceeds UInt64")
    return [
        dict(round=r + 1, arm=i + 1, seed=seed + r, env=arms[i], status="NOT_RUN")
        for r in range(rounds)
        for j in range(len(arms))
        for i in [(r + j) % len(arms)]
    ]


async def execute(rows, key, app, target, out, *, key_lease=False):
    out.mkdir(parents=True, exist_ok=False)

    def save():
        tmp = out / "matrix.tmp"
        tmp.write_text(json.dumps(rows, indent=2) + "\n")
        tmp.replace(out / "matrix.json")

    save()
    for row in rows:
        folder = out / f"pair-{row['round']}-arm-{row['arm']}"
        folder.mkdir()
        try:
            result, = await run_trials(
                key, app, target, folder, [row["seed"]], overrides=row["env"], key_lease=key_lease
            )
        except Exception as exc:
            result = dict(status="FAIL", error=type(exc).__name__)
        row.update(result)
        if row["status"] == "PASS" and not row.get("l2_hits"):
            row.update(status="FAIL", error="no independent board hit")
        save()
        if row["status"] != "PASS":
            return 1
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arm", action="append", type=arm, required=True)
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--seed", type=int, default=11)
    parser.add_argument("--execute", action="store_true")
    for name in ("app", "target", "out"):
        parser.add_argument("--" + name, type=Path)
    parser.add_argument("--key-lease", action="store_true")
    args = parser.parse_args(argv)
    try:
        rows = plan(args.arm, args.rounds, args.seed)
    except ValueError as exc:
        parser.error(str(exc))
    if not args.execute:
        print(json.dumps(rows, indent=2))
        return 0
    if not all((args.app, args.target, args.out)):
        parser.error("--execute requires --app --target --out")
    key = None if args.key_lease else (
        getpass.getpass() if sys.stdin.isatty() else sys.stdin.readline().rstrip("\r\n")
    )
    return asyncio.run(execute(rows, key, args.app, args.target, args.out, key_lease=args.key_lease))


if __name__ == "__main__":
    sys.exit(main())
