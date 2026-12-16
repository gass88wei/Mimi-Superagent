"""Build the offline V4 viewer after unblinding.

    python report.py ROOT OUTPUT.html
    python report.py --self-test

Only F01..F12 scores are included. Coordinates are kept in pt. The true points
identify the coordinate frame per run because the screen-space board and the
local board are disjoint. Use --coords for data outside those bounds.
"""
import argparse
import base64
import csv
import io
import json
import math
import re
from pathlib import Path

from PIL import Image


RUNS = {
    "native": dict(w=3008, h=1692, ox=1184, oy=526, step="47/18"),
    "scaled": dict(w=2560, h=1440, ox=960, oy=400, step="80/33"),
}
METHOD = re.compile(r"F(?:0[1-9]|1[0-2])")
SCORE_FIELDS = "run case group kind method x y px py error exact near region hit"


def rows(path, required):
    with path.open(encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        fields = [s.strip() for s in reader.fieldnames or []]
        if len(fields) != len(set(fields)):
            raise ValueError(f"{path}: duplicate column")
        reader.fieldnames = fields
        missing = set(required.split()) - set(fields)
        if missing:
            raise ValueError(f"{path}: missing columns {sorted(missing)}")
        for record in reader:
            where = f"{path}:{reader.line_num}"
            if None in record or None in record.values():
                raise ValueError(f"{where}: wrong field count")
            yield where, {k: v.strip() for k, v in record.items()}


def number(row, name, where):
    try:
        value = float(row[name])
        if math.isfinite(value):
            return value
    except ValueError:
        pass
    raise ValueError(f"{where}: invalid {name}={row[name]!r}")


def case_id(row, where):
    raw = row["case"]
    if not raw.isascii() or not raw.isdigit() or not 1 <= int(raw) <= 600:
        raise ValueError(f"{where}: invalid case {raw!r}")
    return int(raw)


def flag(row, name, where):
    raw = row[name]
    if name == "region" and not raw:
        return None
    if raw not in ("0", "1"):
        raise ValueError(f"{where}: invalid {name}={raw!r}")
    return int(raw)


def crop_mask(path):
    """Encode one tight, lossless 1-bit foreground crop per run/case."""
    with Image.open(path) as src:
        if src.size != (1280, 1280) or src.mode not in ("1", "L"):
            raise ValueError(f"{path}: expected 1280x1280 grayscale")
        mask = src.convert("L")
    colors = mask.getcolors(2)
    if not colors or any(v not in (0, 255) for _, v in colors):
        raise ValueError(f"{path}: expected only 0 and 255")
    box = mask.getbbox()
    if box is None:
        return None
    tile = mask.crop(box).convert("1", dither=Image.Dither.NONE)
    tile.info.clear()
    buf = io.BytesIO()
    tile.save(buf, format="PNG", compress_level=6)
    # Pixel edges (including half-point offsets), relative to the board.
    return dict(x=box[0]/2, y=box[1]/2, w=tile.width/2, h=tile.height/2,
                png=base64.b64encode(buf.getvalue()).decode("ascii"))


def frame(run, cases, coords):
    if coords != "auto":
        return coords
    cfg = RUNS[run]
    possible = set()
    for name, x, y in (("local", 0, 0), ("screen", cfg["ox"], cfg["oy"])):
        if all(x <= s["x"] <= x+640 and y <= s["y"] <= y+640
               for case in cases.values() for s in case["scores"]):
            possible.add(name)
    if len(possible) != 1:
        raise ValueError(f"{run}: inconsistent or out-of-board true points. "
                         "Check coordinates or set --coords screen|local")
    return possible.pop()


def build(root, coords="auto"):
    by_run = {name: {} for name in RUNS}
    skipped = 0
    seen = set()
    for where, row in rows(root / "scores.csv", SCORE_FIELDS):
        method = row["method"]
        if not METHOD.fullmatch(method):
            skipped += 1
            continue
        run = row["run"]
        n = case_id(row, where)
        if run not in RUNS or row["group"] not in list("ABCDEF") or not row["kind"]:
            raise ValueError(f"{where}: invalid run, group or kind")
        identity = (run, n, method)
        if identity in seen:
            raise ValueError(f"{where}: duplicate {identity}")
        seen.add(identity)
        case = by_run[run].setdefault(n, dict(run=run, n=n, group=row["group"],
                                              kind=row["kind"], scores=[]))
        if (row["group"], row["kind"]) != (case["group"], case["kind"]):
            raise ValueError(f"{where}: conflicting case metadata")
        score = dict(method=method)
        for k in ("x", "y", "px", "py", "error"):
            score[k] = number(row, k, where)
        if score["error"] < 0:
            raise ValueError(f"{where}: negative error")
        for k in ("exact", "near", "region", "hit"):
            score[k] = flag(row, k, where)
        case["scores"].append(score)

    cases = []
    frames = {}
    for run, selected in by_run.items():
        if not selected:
            continue
        frames[run] = frame(run, selected, coords)
        folder = root / run
        schedule = {}
        for where, row in rows(folder / "schedule.csv", "case group kind cx cy"):
            n = case_id(row, where)
            if n in schedule:
                raise ValueError(f"{where}: duplicate case {n}")
            schedule[n] = (where, row)
        for n, case in sorted(selected.items()):
            if n not in schedule:
                raise ValueError(f"{run}: missing schedule case {n}")
            where, row = schedule[n]
            if (row["group"], row["kind"]) != (case["group"], case["kind"]):
                raise ValueError(f"{where}: group/kind differs from scores.csv")
            for k in ("key", "level", "hash"):
                case[k] = row.get(k, "")
            for k in ("cx", "cy"):
                case[k] = number(row, k, where)
            if row.get("hx") or row.get("hy"):
                if not row.get("hx") or not row.get("hy"):
                    raise ValueError(f"{where}: incomplete axis")
                axis = [number(row, k, where) for k in ("hx", "hy")]
                if math.hypot(*axis):
                    case["axis"] = axis
            mask = folder / "masks" / f"{n}.png"
            if not mask.exists():
                for stem in (row["case"], f"{n:03d}", f"{n:04d}"):
                    candidate = mask.with_name(stem + ".png")
                    if candidate.is_file():
                        mask = candidate
                        break
            case["mask"] = crop_mask(mask)
            case["scores"].sort(key=lambda s: s["method"])
            cases.append(case)
    # Load only after release. The viewer also works with the small synthetic self-test.
    lock = root / "selection.json"
    winner = json.loads(lock.read_text())["winner"] if lock.exists() else None
    if winner and (root/"clicks.csv").exists():
        table={(r["run"],int(r["case"])):r for _,r in rows(root/"clicks.csv","run case event shown")}
        for run,selected in by_run.items():
            for idx,case in selected.items():
                r=table[run,idx]
                case.update(path=[],session=r["session"],latency=round(float(r["latency_ms"]),1),
                            actualHit=int(r["hit"]), start=[r["prior_x"],r["prior_y"]])
            for segment in (root/run).glob("segment-*"):
                for part in ("dev","sealed"):
                    for line in (segment/(part+".jsonl")).read_text().splitlines():
                        e=json.loads(line)
                        if e["kind"]!="move" or e["case"] not in selected:
                            continue
                        r=table[run,e["case"]]
                        if str(e["source"])==r["source"] and float(r["shown"])<=e["input"]<=float(r["event"]):
                            selected[e["case"]]["path"].append([round(1000*(e["input"]-float(r["event"])),2),
                                                               round(e["x"],4),round(e["y"],4)])
    return dict(runs=RUNS, frames=frames, cases=cases, skipped=skipped,winner=winner)


def write_report(root, output, coords="auto"):
    data = build(root, coords)
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    payload = payload.replace("<", r"\u003c").replace(">", r"\u003e").replace("&", r"\u0026")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(HTML.replace("__V4_DATA__", payload), encoding="utf-8")
    return data


def self_test():
    """Exercise packaging with disposable generated inputs only."""
    from tempfile import TemporaryDirectory

    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        board = Image.new("L", (1280, 1280))
        board.paste(255, (601, 597, 619, 610))
        board.putpixel((604, 605), 0)
        with (root / "scores.csv").open("w", newline="", encoding="utf-8") as f:
            scores = csv.writer(f)
            scores.writerow(SCORE_FIELDS.split())
            for run in RUNS:
                folder = root / run
                (folder / "masks").mkdir(parents=True)
                x, y = (1489, 827) if run == "native" else (305, 301)
                with (folder / "schedule.csv").open("w", newline="", encoding="utf-8") as g:
                    schedule = csv.writer(g)
                    schedule.writerow("case group kind key level hx hy cx cy hash".split())
                    for n, group, kind in [(1, "B", "target"), (2, "D", "anchor")]:
                        axis = (-1, 0) if n == 1 else ("", "")
                        schedule.writerow([n, group, kind, "</script>", 1, *axis, 305, 301, "toy"])
                        board.save(folder / "masks" / f"{n}.png")
                        for i, method in enumerate(("F01", "F12", "other")):
                            scores.writerow([run, n, group, kind, method, x, y, x+i, y, i,
                                             int(i == 0), 1, 0 if n == 1 and i else "", 1])
        output = root / "toy.html"
        write_report(root, output)
        html = output.read_text(encoding="utf-8")
        result = json.loads(html.split('id="data">', 1)[1].split("</script>", 1)[0])
        cases = result["cases"]
        flags = cases[0]["scores"]
        if not (html.count("</script>") == 2 and len(cases) == 4 and result["skipped"] == 4
                and result["frames"] == {"native": "screen", "scaled": "local"}
                and cases[1]["kind"] == "anchor" and cases[0]["axis"] == [-1, 0]
                and [s["method"] for s in flags] == ["F01", "F12"]
                and [s["region"] for s in flags] == [None, 0]):
            raise AssertionError("unexpected embedded data")
        mask = cases[0]["mask"]
        restored = Image.new("L", board.size)
        with Image.open(io.BytesIO(base64.b64decode(mask["png"]))) as tile:
            restored.paste(tile, (int(2*mask["x"]), int(2*mask["y"])))
        if restored.tobytes() != board.tobytes():
            raise AssertionError("mask did not round-trip")
    print("PASS: toy CSV, frames, F-only rows, anchors, region null/0, HTML, lossless crop")


def main():
    parser = argparse.ArgumentParser(description="V4 揭盲后离线结果浏览器")
    parser.add_argument("root", type=Path, nargs="?")
    parser.add_argument("output", type=Path, nargs="?")
    parser.add_argument("--self-test", action="store_true", help="只使用临时生成的样例自检")
    parser.add_argument("--coords", choices=("auto", "screen", "local"), default="auto")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    if args.root is None or args.output is None:
        parser.error("expected ROOT OUTPUT.html")
    if args.output.suffix.lower() not in (".html", ".htm"):
        parser.error("output must be an HTML file")
    try:
        data = write_report(args.root, args.output, args.coords)
    except (OSError, ValueError, csv.Error) as exc:
        parser.error(str(exc))
    print(f"{args.output}: {len(data['cases'])} cases, "
          f"{sum(len(c['scores']) for c in data['cases'])} F scores, "
          f"{data['skipped']} other rows skipped, coordinates {data['frames']}")


HTML = r'''<!doctype html>
<html lang="zh-CN"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:">
<title>V4 · 视觉定位实验报告</title>
<style>
:root{color-scheme:light;--ink:#172c39;--dim:#566e7b;--rule:#dbe4e7;--teal:#007568;--wash:#e1f5ef;--red:#b34224;--blue:#2451a4}
*{box-sizing:border-box}
body{background:#f3f6f7;color:var(--ink);font:14px/1.55 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif;font-variant-numeric:tabular-nums;margin:0}
main{max-width:1440px;margin:auto;padding:32px clamp(12px,3.6vw,56px)}
h1,h2,h3,p{margin:0}
h1{font-size:clamp(24px,3.5vw,34px);letter-spacing:.02em;font-weight:760;line-height:1.25}
h2{font-size:19px}h3{font-size:15px}
small,.sub,footer{font-size:12px;color:var(--dim);line-height:1.7}
header,.row,.heading,.filters,.controls,.legend,.brand{display:flex;flex-wrap:wrap;align-items:center;gap:10px}
header,.heading{justify-content:space-between}
header{margin-bottom:22px}
.brand{font-size:12px;letter-spacing:.13em;color:var(--teal);font-weight:750;margin-bottom:8px}
.logo{border:2px solid currentColor;display:grid;place-items:center;width:20px;height:20px;border-radius:50%}
.logo:after{content:"";width:6px;height:6px;border-radius:50%;background:currentColor}
nav{display:flex;gap:18px}a{color:var(--teal);font-weight:600;text-decoration:none}a:hover{text-decoration:underline}
section,.filters{margin-bottom:18px;padding:20px;background:white;border:1px solid var(--rule);box-shadow:0 3px 8px #11273604;border-radius:16px}
.filters{gap:16px;padding:14px 18px}
button,input,select{font:inherit;color:inherit;background:white;border:1px solid #cddadd;border-radius:8px;padding:7px 11px;min-height:34px}
button,select,input[type=checkbox],label{cursor:pointer}
button:hover:enabled,select:hover{border-color:var(--teal);color:var(--teal)}
button:disabled{opacity:.45;cursor:default}
:focus-visible{outline:3px solid #70b8e3;outline-offset:1px}
label{display:inline-flex;align-items:center;gap:6px}
input[type=checkbox]{accent-color:var(--teal);width:16px;min-height:16px}
input[type=search]{width:112px}
.segment{display:inline-flex;gap:2px;background:#edf2f4;border-radius:9px;padding:3px}
.segment button{border:0;background:none;min-width:32px;min-height:30px;padding:4px 9px;font-size:13px;font-weight:600;border-radius:7px}
.segment button[aria-pressed=true]{background:var(--ink);color:white}
#reset{margin-left:auto}
.kpis{display:grid;grid-template-columns:repeat(5,minmax(0,1fr));gap:12px;margin-bottom:18px}
.kpi{border:1px solid var(--rule);background:white;border-radius:14px;padding:14px 18px}
.kpi b{display:block;font-size:clamp(22px,2.2vw,30px);letter-spacing:-.03em}
.kpi:first-child{background:#123d42;color:white;border-color:#123d42}
.kpi:first-child small{color:#bde5de}
.heading{margin-bottom:14px}
.scroll{overflow:auto;border:1px solid var(--rule);border-radius:11px}
table{border-collapse:collapse;width:100%;font-size:13px;white-space:nowrap}
th,td{text-align:right;padding:9px 12px;border-bottom:1px solid #e8edef}
th{font-weight:600;font-size:12px;background:#f3f7f8;color:var(--dim)}
td:first-child,th:first-child{text-align:left;position:sticky;left:0;background:white;z-index:1}
th:first-child{background:#f3f7f8}
tbody tr:last-child td{border:none}
tbody tr:hover td{background:#f6faf9}
tr.active td{background:#eaf6f3}
th button,td button{min-height:0;border:none;padding:0;background:transparent;font-weight:650}
td button{color:var(--teal);text-decoration:underline;text-underline-offset:3px}
td small{font-size:11px;display:block;line-height:1.4}
.rate{display:inline-block;min-width:84px;text-align:right}
.track{display:block;border-radius:2px;background:#e9efef;height:3px;margin-top:3px;overflow:hidden}
.track i{height:100%;display:block;background:var(--teal)}
.note{margin-top:10px}
.pill{display:inline-block;font-size:12px;font-weight:650;white-space:nowrap;padding:3px 9px;border-radius:6px;background:#edf2f4}
.good{color:var(--teal);background:var(--wash)}.warn{color:#945111;background:#fff1d9}.bad{color:#ac3625;background:#ffebe7}
.controls{margin-bottom:16px;gap:8px}
#pick{max-width:100%;min-width:180px}
#position{min-width:72px;text-align:center}
#detail{border-top:1px solid var(--rule);padding-top:16px}
.grid{display:grid;grid-template-columns:1.1fr 1fr;gap:18px}
.grid>div{min-width:0}
.legend{gap:14px;font-size:12px;color:var(--dim)}
.dot,.ring{display:inline-block;width:11px;height:11px;border-radius:50%;margin-right:5px;vertical-align:-1px}
.dot{background:#00ad97}.ring{border:2px solid #f9623c}
canvas{display:block;width:100%;border-radius:12px;background:#112534}
#zoom{aspect-ratio:5/4}#scene{aspect-ratio:16/9}
.canvashead{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap;margin:10px 0;min-height:36px}
#stats{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin:12px 0}
#stats>div{border-left:3px solid var(--rule);padding-left:10px}
#stats b{display:block;font-size:15px}
#meta,#bdetail,#geometry{overflow-wrap:anywhere}
#bdetail{border-radius:9px;background:#eff4fb;color:#284e77;padding:12px;font-size:13px;margin-top:12px}
#compare{margin-top:16px}
.empty{padding:24px;text-align:center;color:var(--dim);background:#f8fafb;border-radius:12px}
footer{padding-bottom:20px}
[hidden]{display:none!important}
@media(max-width:920px){.kpis{grid-template-columns:repeat(3,1fr)}.grid{grid-template-columns:1fr}.kpi{padding:12px}.filters{gap:10px}}
@media(max-width:600px){main{padding-top:18px}section,.filters{padding:13px}.kpis{grid-template-columns:1fr 1fr;gap:8px}.kpi:last-child{grid-column:1/-1}.segment button{padding:4px 7px;min-width:27px}th,td{padding:8px}.filters{font-size:13px}#pick{width:100%}#stats b{font-size:13px}}
</style>
</head><body><main>
<header><div><div class="brand"><span class="logo"></span> V4 &nbsp; / &nbsp; BLACK BOX</div>
<h1>视觉定位实验报告</h1></div>
<nav><a href="#rank">方法排行</a><a href="#inspect">逐例查看</a><a href="#local">B 组区域</a></nav></header>
<section id="intro"><h2 id="locked"></h2><p id="desc"></p>
<p class="sub">默认显示 F 组独立盲测。命中指候选点进入目标，精确指两轴各偏离实测不到 0.001 pt。近邻允许各一格。区域比较限已定义生成轴的双峰图形，要求实测与预测都在前景且同侧。上方汇总随筛选变化，单个方法请看下表。</p>
<details><summary>查看 12 个定位函数</summary><p>F01 包围框中心 · F02 前景质心 · F03 欧氏距离 · F04 曼哈顿距离 · F05 棋盘距离 · F06 双倍格宽 B2 · F07 B2 外移 · F08 B2 质心解并列（重建） · F09 局部面积 · F10 距离加权（上一图 F06 预测为代理起点） · F11 多尺度 · F12 平滑加权中心</p></details></section>
<div class="filters" aria-label="全局筛选">
<div id="run" class="segment" role="group" aria-label="显示条件"></div>
<div id="group" class="segment" role="group" aria-label="实验组"></div>
<label>方法 <select id="method"></select></label>
<label><input type="checkbox" id="anchors">含 D 组锚点</label>
<button id="reset">重置筛选</button></div>
<div class="kpis" id="summary" aria-live="polite"></div>
<section id="rank">
<div class="heading"><div><h2>方法排行 <span class="pill">F01 – F12</span></h2>
<p class="sub" id="scope"></p></div><span class="sub">点击列名排序 · 点击方法查看案例</span></div>
<div id="leader"></div>
<p class="sub note">汇总按评分行等权计算。精确、近邻、区域和命中均采用原始标记，彼此可重叠。仅命中指命中目标但未精确定位。区域空值不参与该项分母。误差单位为 pt，P95 采用最近秩，排序使用未舍入值。</p>
</section>
<section id="inspect">
<div class="heading"><h2>逐例查看</h2><div class="legend"><span><i class="dot"></i>实测点</span><span><i class="ring"></i>预测</span><span>白色为目标前景</span></div></div>
<div class="controls">
<select id="outcome" aria-label="案例结果"><option value="all">所有结果</option><option value="exact">精确定位</option><option value="only">仅命中</option><option value="miss">未命中</option><option value="wrong">区域错误</option><option value="amb">B 组区域模糊</option></select>
<input type="search" inputmode="numeric" id="search" placeholder="案例编号" aria-label="按完整案例编号筛选">
<select id="pick" aria-label="选择案例"></select>
<div class="row"><button id="prev" aria-label="上一例">←</button><span id="position" class="sub"></span><button id="next" aria-label="下一例">→</button></div>
<label>查看 <select id="focus"></select></label>
</div>
<p id="none" class="empty" hidden>没有符合条件的记录。可更改全局筛选、结果或编号。</p>
<div id="detail">
<div class="heading"><div><h3 id="title"></h3><div class="sub" id="meta"></div></div><div id="flags" class="row"></div></div>
<div class="grid">
<div><div class="canvashead"><h3>局部放大</h3>
<div id="magnify" class="segment" role="group" aria-label="局部视野"></div></div>
<canvas id="zoom" role="img" aria-label="目标掩码上的实测点与预测点局部对照"></canvas>
<p class="sub note" id="zoomnote"></p></div>
<div><div class="canvashead"><h3>场景与输入轨迹</h3><span id="dimensions" class="sub"></span></div>
<canvas id="scene" role="img" aria-label="按屏幕尺寸还原目标与两个点的位置"></canvas>
<p class="sub note" id="geometry"></p>
<div class="row"><label><input type="checkbox" id="motion" checked>显示移动事件</label><input id="moment" type="range" min="-200" max="0" value="0"><span id="timing">0 ms</span></div><p id="trackinfo" class="sub"></p>
<div id="stats"></div>
<p class="sub" id="coordnote"></p></div></div>
<div id="bdetail" hidden></div>
<div class="canvashead"><h3>同一案例的方法对照</h3><span class="sub">按全局筛选显示 · 结果与编号仅筛选上方浏览列表</span></div>
<div id="compare"></div></div>
</section>
<section id="local"><div class="heading"><div><h2>B 组 · 局部区域判定</h2>
<p class="sub" id="bscope"></p></div><button id="showB">查看 B 组</button></div>
<div id="btable"></div>
<p class="sub note">区域正确率 = region 为 1 的行数 ÷ 有判定的行数。仅对提供方向轴的记录计算轴向偏差，取（预测 − 实测点）在有向单位轴上的投影。正值沿轴方向，负值与轴相反。投影只描述位置，不补判模糊区域。</p>
</section>
<footer><p id="source"></p>
<p>图像按原始掩码与显示条件重建，虚线框为 640 × 640 pt 画布。标记大小固定以便辨认，数值取自评分文件。数据和图像都在此文件内，可离线查看。</p></footer>
</main>
<script type="application/json" id="data">__V4_DATA__</script>
<script>
"use strict";
const $ = id => document.getElementById(id);
const data = JSON.parse($("data").textContent);
$("data").remove();
const all = data.cases.flatMap(c => c.scores.map(s => ({c,s})));
const methods = [...new Set(all.map(r => r.s.method))].sort();
const num = (x,d=2) => x==null ? "—" : x.toFixed(d);
const signed = x => (x>0?"+":"")+num(x);
const pct = (n,d) => d ? num(100*n/d,2)+"%" : "—";
const count = n => n.toLocaleString("zh-CN");
const avg = a => a.length ? a.reduce((s,x)=>s+x,0)/a.length : null;
const pair = (x,y) => `(${num(x,3)}, ${num(y,3)})`;
const key = c => c.run+"-"+c.n;
const caseName = c => `${c.run} · ${c.group} 组 #${String(c.n).padStart(3,"0")}`;
const only = s => s.hit===1 && s.exact===0;
const outcomes = {
  all:()=>true, exact:({s})=>s.exact, only:({s})=>only(s), miss:({s})=>!s.hit,
  wrong:({s})=>s.region===0, amb:({c,s})=>c.group==="B" && s.region===null
};
const state = {run:"all",group:"all",magnify:"target",method:"all",focus:"",id:"",
               sort:"exact",dir:-1};
let filtered=[], entries=[], current=null;

function segment(id,spans,handler){
  for(const [value,label] of spans){
    const b = document.createElement("button");
    b.textContent=label;
    b.value=value;
    b.onclick=()=>{state[id]=value; mark(id); handler()};
    $(id).append(b);
  }
  mark(id);
}
function mark(id){
  for(const b of $(id).children) b.setAttribute("aria-pressed",String(state[id]===b.value));
}
function options(id,items,selected){
  const f=document.createDocumentFragment();
  for(const [v,name] of items) f.append(new Option(name,v));
  $(id).replaceChildren(f);
  if(selected!=null) $(id).value=selected;
}
function table(id,heads,body,empty="当前筛选下没有评分记录"){
  // Only fixed labels, numbers and validated method IDs are interpolated.
  $(id).innerHTML=body.length ?
    `<div class="scroll"><table><thead><tr>${heads.map(h=>"<th scope='col'>"+h+"</th>").join("")}</tr></thead><tbody>${body.join("")}</tbody></table></div>` :
    `<p class="empty">${empty}</p>`;
}
function row(cells,active=false){
  return `<tr class="${active?"active":""}">${cells.map(x=>"<td>"+x+"</td>").join("")}</tr>`;
}
function badge(s){
  if(s.exact) return '<span class="pill good">精确定位</span>';
  if(s.hit) return '<span class="pill warn">仅命中 · 未精确</span>';
  return '<span class="pill bad">未命中</span>';
}
function summarize(rows){
  const n=rows.length;
  const errors=rows.map(r=>r.s.error).sort((a,b)=>a-b);
  const result={n,mean:avg(errors),max:errors[n-1],p95:errors[Math.ceil(n*.95)-1],
    median:n?(errors[Math.floor((n-1)/2)]+errors[Math.floor(n/2)])/2:null,
    rms:n?Math.sqrt(avg(errors.map(x=>x*x))):null};
  for(const name of ["exact","near","region","hit","only"]){
    let valid=0,yes=0;
    for(const {s} of rows){
      const v=name==="only"?only(s):s[name];
      if(v!==null){ valid++; if(v) yes++; }
    }
    result[name]=valid?yes/valid:null;
    result[name+"N"]=valid;
    result[name+"Y"]=yes;
  }
  return result;
}
function groups(rows){
  return methods.map(m=>[m,rows.filter(r=>r.s.method===m)]).filter(([,a])=>a.length);
}
function rate(a,k){
  const n=a[k+"Y"], d=a[k+"N"];
  if(!d) return "—<small>0 / 0</small>";
  return `<span class="rate">${pct(n,d)}<span class="track"><i style="width:${100*n/d}%"></i></span><small>${n} / ${d}</small></span>`;
}
function renderSummary(){
  const a=summarize(filtered), size=new Set(filtered.map(r=>r.c)).size;
  const cards=[["精确定位","exact"],["近邻","near"],["区域正确","region"],["命中目标","hit"]];
  $("summary").innerHTML=cards.map(([label,k])=>`<div class="kpi"><span>${label}</span>
    <b>${pct(a[k+"Y"],a[k+"N"])}</b><small>${count(a[k+"Y"])} / ${count(a[k+"N"])} 行</small></div>`).join("")+
    `<div class="kpi">平均误差 · pt<b>${num(a.mean)}</b><small>P95 &nbsp; ${num(a.p95)} pt</small></div>`;
  $("scope").textContent=`${state.run==="all"?"全部条件":state.run} · ${state.group==="all"?"全部组":state.group+" 组"} · ${size} 个条件案例 · ${count(a.n)} 条评分 · ${$("anchors").checked?"含锚点":"已排除锚点"}`;
}
const columns=[["method","方法"],["n","行数"],["exact","精确率"],["near","近邻率"],["region","区域正确率"],["hit","命中率"],["only","仅命中率"],["mean","平均误差"],["median","中位数"],["p95","P95"],["rms","RMSE"],["max","最大误差"]];
function methodLink(m){return `<button data-method="${m}">${m}</button>`}
function ranking(){
  const records=groups(filtered).map(([method,rs])=>({method,...summarize(rs)}));
  records.sort((a,b)=>{
    const x=a[state.sort],y=b[state.sort];
    if(x==null && y!=null) return 1;
    if(y==null && x!=null) return -1;
    return state.dir*(x>y?1:x<y?-1:0)||a.method.localeCompare(b.method);
  });
  const headers=columns.map(([k,label])=>`<button data-sort="${k}">${label}${state.sort===k?(state.dir>0?" ↑":" ↓"):""}</button>`);
  const body=records.map(a=>row([methodLink(a.method),a.n,
    ...["exact","near","region","hit","only"].map(k=>rate(a,k)),
    ...["mean","median","p95","rms","max"].map(k=>num(a[k]))]));
  table("leader",headers,body);
}
function localPoints({c,s}){
  const cfg=data.runs[c.run], screen=data.frames[c.run]==="screen";
  const x=screen?cfg.ox:0,y=screen?cfg.oy:0;
  return [[s.x-x,s.y-y],[s.px-x,s.py-y]];
}
function projection(r){
  const {c}=r;
  if(!c.axis) return null;
  const [x,y]=c.axis, len=Math.hypot(x,y);
  const [truth,pred]=localPoints(r).map(([u,v])=>((u-c.cx)*x+(v-c.cy)*y)/len);
  return {truth,pred,diff:pred-truth};
}
function bAnalysis(){
  const bs=filtered.filter(r=>r.c.group==="B"), a=summarize(bs);
  $("bscope").textContent=`${a.n} 条评分 · 有判定 ${a.regionN} · 模糊 ${a.n-a.regionN} · 区域正确率 ${pct(a.regionY,a.regionN)}`;
  const body=groups(bs).map(([m,rs])=>{
    const t=summarize(rs), offsets=rs.map(projection).filter(Boolean).map(v=>v.diff);
    return row([m,t.n,t.regionY,t.regionN-t.regionY,t.n-t.regionN,rate(t,"region"),
      rs.filter(({s})=>s.hit && s.region===0).length,offsets.length,
      num(avg(offsets)),num(avg(offsets.map(Math.abs)))]);
  });
  table("btable",["方法","行数","正确","错误","模糊","区域正确率","命中但区域错","有轴行数","轴向均差 / pt","轴向绝对均差 / pt"],body,
    "当前筛选没有 B 组记录。");
}

function refresh(){
  state.method=$("method").value;
  filtered=all.filter(({c,s})=>
    (state.run==="all" || state.run===c.run) &&
    (state.group==="all" || state.group===c.group) &&
    (state.method==="all" || state.method===s.method) &&
    ($("anchors").checked || c.kind!=="anchor"));
  renderSummary();
  ranking();
  bAnalysis();
  browse();
}
function browse(){
  const q=$("search").value.trim(), matches=outcomes[$("outcome").value];
  const index=new Map();
  for(const r of filtered){
    if((q && Number(q)!==r.c.n)||!matches(r)) continue;
    if(!index.has(r.c)) index.set(r.c,[]);
    index.get(r.c).push(r);
  }
  entries=[...index.values()];
  const id=entries.findIndex(rs=>key(rs[0].c)===state.id);
  options("pick",entries.map((rs,i)=>[String(i),caseName(rs[0].c)]));
  selectCase(Math.max(0,id));
}
function selectCase(i){
  const rs=entries[i]||[];
  current=rs.find(r=>r.s.method===state.focus)||rs[0]||null;
  $("detail").hidden=!current;
  $("none").hidden=!!current;
  $("pick").disabled=$("focus").disabled=!current;
  $("prev").disabled=i<=0;
  $("next").disabled=i>=entries.length-1;
  $("position").textContent=`${current?i+1:0} / ${entries.length}`;
  $("pick").value=String(i);
  options("focus",rs.map(r=>[r.s.method,r.s.method]),current?.s.method);
  if(!current) return;
  const {c,s}=current, cfg=data.runs[c.run];
  state.id=key(c);
  state.focus=s.method;
  $("title").textContent=`${caseName(c)}  /  ${s.method}  ·  ${c.kind}`;
  $("meta").textContent=[c.key && "键 "+c.key,c.level && "级别 "+c.level,c.hash && "哈希 "+c.hash].filter(Boolean).join("  ·  ");
  $("flags").innerHTML=badge(s)+`<span class="pill">误差 ${num(s.error,4)} pt</span>`;
  $("dimensions").textContent=`${cfg.w} × ${cfg.h} pt · 步长 ${cfg.step} pt`;
  $("geometry").textContent=`画布原点 (${cfg.ox}, ${cfg.oy}) · 局部目标中心 ${pair(c.cx,c.cy)} pt`;
  $("trackinfo").textContent=c.path ? "Skydive "+(c.actualHit?"命中":"误点")+" · 第 "+c.session+" 段 · "+c.latency+" ms · "+c.path.length+" 个移动采样，按下为 0 ms。黄点为采样，连线仅作辅助。" : "";
  const values=[["实测点",pair(s.x,s.y)],["预测",pair(s.px,s.py)],
    ["Δx / Δy",signed(s.px-s.x)+" / "+signed(s.py-s.y)],["欧氏误差",num(s.error,4)]];
  $("stats").innerHTML=values.map(([k,v])=>`<div><small>${k} · pt</small><b>${v}</b></div>`).join("");
  $("coordnote").textContent=`坐标采用${data.frames[c.run]==="screen"?"屏幕":"画布局部"}坐标系，向右、向下为正。差值为预测减实测点。`;
  $("bdetail").hidden=c.group!=="B";
  if(c.group==="B"){
    const p=projection(current);
    const status=s.region===null?"模糊，未计入分母":s.region?"正确":"错误";
    $("bdetail").textContent=`B 组区域判定 · ${status}。`+(p?
      `蓝色箭头为有向轴 ${pair(...c.axis)}。相对目标中心，实测点投影 ${signed(p.truth)} pt，预测投影 ${signed(p.pred)} pt，轴向偏差 ${signed(p.diff)} pt。`:
      "此例未提供有效方向轴。");
  }
  const yn=x=>x?"是":"否";
  const cells=filtered.filter(r=>r.c===c).map(({s:t})=>row([
    methodLink(t.method),badge(t),pair(t.px,t.py),signed(t.px-t.x),signed(t.py-t.y),num(t.error,4),
    yn(t.exact),yn(t.near),t.region===null?(c.group==="B"?"模糊":"—"):(t.region?"正确":"错误"),yn(t.hit)
  ],t===s));
  table("compare",["方法","结果","预测坐标 / pt","Δx","Δy","误差 / pt","精确","近邻","区域","命中"],cells);
  renderImages();
}

// Mask pixels are 2 per pt. The crop origin is retained in board coordinates.
// The view transform is shared by the mask, board outline, axis and markers.
function view(r,scene){
  const {c}=r, cfg=data.runs[c.run], m=c.mask;
  if(scene) return [-cfg.ox,-cfg.oy,cfg.w,cfg.h];
  const [a,b]=localPoints(r);
  if(state.magnify==="fine") return [a[0]-10,a[1]-8,20,16];
  if(state.magnify==="board") return [0,0,640,640];
  const x=m?m.x:c.cx, y=m?m.y:c.cy;
  const points=[[x,y],[x+(m?.w||0),y+(m?.h||0)],a];
  if(state.magnify==="both") points.push(b);
  const xs=points.map(p=>p[0]),ys=points.map(p=>p[1]);
  const l=Math.min(...xs),t=Math.min(...ys),right=Math.max(...xs),bottom=Math.max(...ys);
  const h=Math.max(16,1.3*(bottom-t),1.3*(right-l)*.8);
  return [(l+right-h*1.25)/2,(t+bottom-h)/2,h*1.25,h];
}

function draw(canvas,r,image,scene){
  const {c}=r, m=c.mask, ctx=canvas.getContext("2d");
  const ratio=Math.max(1,Math.min(window.devicePixelRatio||1,3));
  const W=canvas.clientWidth,H=canvas.clientHeight;
  if(!W||!H) return;
  canvas.width=Math.round(W*ratio);
  canvas.height=Math.round(H*ratio);
  ctx.scale(canvas.width/W,canvas.height/H);
  const [l,t,w,h]=view(r,scene), z=Math.min(W/w,H/h);
  const X=x=>(W-w*z)/2+(x-l)*z,Y=y=>(H-h*z)/2+(y-t)*z;
  ctx.fillStyle="#102431";
  ctx.fillRect(0,0,W,H);
  ctx.fillStyle="#1c3748";
  ctx.fillRect(X(0),Y(0),640*z,640*z);
  if(image && m){
    // Screen blend makes the zero background transparent and keeps 255 white.
    ctx.globalCompositeOperation="screen";
    ctx.imageSmoothingEnabled=z<2;
    ctx.drawImage(image,X(m.x),Y(m.y),m.w*z,m.h*z);
    ctx.globalCompositeOperation="source-over";
  }
  ctx.setLineDash([4,4]);
  ctx.strokeStyle="#86aec0";
  ctx.strokeRect(X(0),Y(0),640*z,640*z);
  ctx.setLineDash([]);
  function line(x,y,u,v,color,width){
    ctx.beginPath();ctx.moveTo(x,y);ctx.lineTo(u,v);
    ctx.lineWidth=width;ctx.strokeStyle=color;ctx.stroke();
  }
  if(!scene && c.group==="B" && c.axis){
    const angle=Math.atan2(c.axis[1],c.axis[0]), x=X(c.cx),y=Y(c.cy);
    const u=x+Math.cos(angle)*W*.19,v=y+Math.sin(angle)*W*.19;
    const blue="#498cf5";
    line(x,y,u,v,blue,2);
    for(const turn of [-.5,.5]) line(u,v,u-9*Math.cos(angle+turn),v-9*Math.sin(angle+turn),blue,2);
  }
  if(c.path && $("motion").checked) {
    const moment=+$("moment").value;
    const samples=c.path.filter(a=>a[0]<=moment);
    let prev=null;
    ctx.setLineDash([2,3]);
    for(const [,px,py] of samples){
      const next=[X(px),Y(py)];
      if(prev)line(...prev,...next,"#fdc04e",1.2);
      ctx.beginPath();ctx.arc(...next,2.2,0,2*Math.PI);ctx.fillStyle="#ffbb35";ctx.fill();
      prev=next;
    }
    ctx.setLineDash([]);
  }
  const [[ax,ay],[bx,by]]=localPoints(r);
  const x=X(ax),y=Y(ay),u=X(bx),v=Y(by);
  ctx.setLineDash([4,3]);
  line(x,y,u,v,"#ef603a",1.6);
  ctx.setLineDash([]);
  function circle(x,y,radius,fill,stroke,width){
    ctx.beginPath();ctx.arc(x,y,radius,0,Math.PI*2);
    if(fill){ctx.fillStyle=fill;ctx.fill()}
    ctx.strokeStyle=stroke;ctx.lineWidth=width;ctx.stroke();
  }
  const size=scene?6:9;
  circle(x,y,scene?3:4.5,"#00d6ad","#093c3d",1.5);
  circle(u,v,size,null,"#652814",3.5);
  circle(u,v,size,null,"#ff7649",2.3);
  for(const d of [-1,1]){
    line(u+d*(size-2),v,u+d*(size+4),v,"#ff7649",2);
    line(u,v+d*(size-2),u,v+d*(size+4),"#ff7649",2);
  }
  if(!scene){
    const bar=10**Math.floor(Math.log10(W*.28/z));
    const units=[5,2,1].find(k=>k*bar*z<=W*.28)*bar;
    ctx.fillStyle="#0c1d29cf";ctx.fillRect(8,H-34,units*z+24,28);
    ctx.fillStyle="white";ctx.font="11px sans-serif";
    ctx.fillText(units+" pt",16,H-19);
    line(16,H-12,16+units*z,H-12,"white",2);
    const off=(a,b)=>a<0||b<0||a>W||b>H;
    $("zoomnote").textContent=[
      `当前视野宽 ${num(W/z,1)} pt`,
      !m && "掩码无前景", off(x,y) && "实测点在视野外",
      off(u,v) && "预测在视野外，可切换至「含双点」",
      "标记重叠时以评分为准"
    ].filter(Boolean).join(" · ");
  }
}

// Keep only the current decoded crop. A late image load never paints a new case.
let loaded=null;
function renderImages(){
  if(!current) return;
  const c=current.c;
  if(loaded?.c!==c){
    const slot=loaded={c,image:null};
    if(c.mask){
      const img=new Image();
      img.onload=()=>{if(slot===loaded){slot.image=img;paint()}};
      img.onerror=()=>{if(slot===loaded){slot.failed=true;paint()}};
      img.src="data:image/png;base64,"+c.mask.png;
    }
  }
  paint();
}
function paint(){
  if(!current||loaded?.c!==current.c) return;
  draw($("zoom"),current,loaded.image,false);
  draw($("scene"),current,loaded.image,true);
  if(loaded.failed) $("zoomnote").textContent="掩码解码失败，当前只显示点位。";
  else if(loaded.c.mask&&!loaded.image) $("zoomnote").textContent="正在解码掩码…";
}
function chooseMethod(m,fromRank){
  state.focus=m;
  $("outcome").value="all";
  if(fromRank) $("search").value="";
  const r=filtered.find(r=>r.s.method===m && key(r.c)===state.id) ||
          filtered.find(r=>r.s.method===m);
  if(r) state.id=key(r.c);
  browse();
  if(fromRank) $("inspect").scrollIntoView();
}
$("leader").onclick=e=>{
  const {method,sort}=e.target.dataset;
  if(method) chooseMethod(method,true);
  if(sort){
    const desc=["exact","near","region","hit","n"].includes(sort);
    state.dir=state.sort===sort?-state.dir:(desc?-1:1);
    state.sort=sort;
    ranking();
  }
};
$("compare").onclick=e=>{if(e.target.dataset.method) chooseMethod(e.target.dataset.method,false)};
$("focus").onchange=()=>{state.focus=$("focus").value; selectCase(+$("pick").value)};
$("pick").onchange=()=>selectCase(+$("pick").value);
$("prev").onclick=()=>selectCase(+$("pick").value-1);
$("next").onclick=()=>selectCase(+$("pick").value+1);
$("outcome").onchange=browse;
$("search").oninput=browse;
$("method").onchange=$("anchors").onchange=refresh;
$("showB").onclick=()=>{state.group="B";mark("group");refresh()};
$("reset").onclick=()=>{
  Object.assign(state,{run:"all",group:"all",magnify:"target",focus:"",id:"",sort:"exact",dir:-1});
  for(const id of ["run","group","magnify"]) mark(id);
  $("method").value=$("outcome").value="all";
  $("anchors").checked=false;
  $("search").value="";
  refresh();
};
segment("run",[["all","全部条件"],["native","原生"],["scaled","缩放"]],refresh);
segment("group",[["all","全部组"],...[..."ABCDEF"].map(g=>[g,g])],refresh);
segment("magnify",[["target","目标"],["fine","实测点附近"],["both","含双点"],["board","画布"]],paint);
options("method",[["all","全部方法"],...methods.map(m=>[m,m])],"all");
$("source").textContent=`来源 scores.csv · ${data.cases.length} 个条件案例 · ${count(all.length)} 条 F01–F12 评分 · 跳过 ${count(data.skipped)} 条其他方法记录。仅统计文件中实际存在的行。`;
$("motion").onchange=paint;
$("moment").oninput=()=>{$("timing").textContent=$("moment").value+" ms";paint()};
window.addEventListener("resize",paint);
$("reset").onclick();
if(data.winner){
  const lockedRows=all.filter(r=>r.c.group==="F" && r.s.method===data.winner);
  const a=summarize(lockedRows);
  $("locked").textContent="盲测锁定方法 "+data.winner+" · "+a.n+" 个未见目标";
  $("desc").textContent="精确复现 "+a.exactY+"/"+a.n+"　·　近邻 "+a.nearY+"/"+a.n+"　·　区域 "+a.regionY+"/"+a.regionN+"　·　有效命中 "+a.hitY+"/"+a.n+"　·　平均残差 "+num(a.mean)+" pt";
  state.group="F";state.focus=data.winner;mark("group");refresh();
}else{$("intro").hidden=true}
</script>
</body></html>'''


if __name__ == "__main__":
    main()
