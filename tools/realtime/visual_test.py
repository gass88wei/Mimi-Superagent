"""Offline independent board scoring."""
import json
import statistics


def read_events(path):
    return [
        json.loads(l)
        for l in path.read_text().splitlines(keepends=True)
        if l.endswith("\n")
    ]


def summarize(events):
    if not events or events[-1]["kind"] != "complete":
        raise ValueError("no complete 60-second run")
    visible = {}
    values = []
    misses = 0
    matched = set()
    for e in events:
        if e["kind"] == "visible":
            visible[e["turn"]] = e["shown"]
        if e["kind"] != "down" or e["turn"] == 0:
            continue
        i = e["turn"]
        if not e["correct"]:
            misses += 1
            continue
        if (
            i in matched
            or i not in visible
            or visible[i] != e["shown"]
            or e["down"] < visible[i]
            or e["down"] >= events[-1]["deadline"]
        ):
            raise ValueError("invalid presentation or hit")
        matched.add(i)
        values.append((e["down"] - visible[i]) * 1000)
    if (
        matched != set(range(1, len(values) + 1))
        or events[-1]["hits"] != len(values)
        or abs(events[-1]["deadline"] - visible[1] - 60) > 0.0001
        or events[-1]["misses"] != misses
    ):
        raise ValueError("counter mismatch")
    return {
        "hits": len(values),
        "misses": misses,
        "mean_ms": statistics.mean(values) if values else None,
        "median_ms": statistics.median(values) if values else None,
        "p95_ms": sorted(values)[(95 * len(values) - 1) // 100] if values else None,
        "unfinished": len([i for i in visible if i > 0 and i not in matched]),
    }


if __name__ == "__main__":
    import argparse
    from pathlib import Path
    parser = argparse.ArgumentParser()
    parser.add_argument("--summary", type=Path, required=True)
    print(json.dumps(summarize(read_events(parser.parse_args().summary))))
