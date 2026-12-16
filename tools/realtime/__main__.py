"""Local-only, opt-in experiment. No service is started by the Mimi agent."""

import argparse
import asyncio
import json
import os
import struct
from pathlib import Path

from aiohttp import WSMsgType, web

from .benchmark import run_benchmark
from .desktop import Desktop, MacWindow, Practice
from .dispatch import DeepSeek, Demo
from .fusion import VIP5Model, stop_requested
from .remote_asr import LANGUAGES, MODEL, RemoteASR
from .session import Session

HERE = Path(__file__).resolve().parent
FRONTEND = HERE.parents[1] / "frontend" / "web"
ASSETS = {
    "/": HERE / "index.html",
    "/lab.js": HERE / "lab.js",
    **{
        "/" + f: FRONTEND / f
        for f in (
            "features/asr/capture.js",
            "shared/browser_runtime/pointer-beam.js",
            "shared/optical/motion-v4.js",
            "shared/optical/sweep05-v45.js",
        )
    },
}


def application(make_session, mode, voice):
    busy = False

    @web.middleware
    async def local(req, handler):
        host = "127.0.0.1:" + str(req.transport.get_extra_info("sockname")[1])
        if req.host != host or (
            req.path == "/stream" and req.headers.get("Origin") != "http://" + host
        ):
            raise web.HTTPForbidden()
        return await handler(req)

    async def asset(req):
        return web.FileResponse(
            ASSETS[req.path],
            headers={
                "Content-Security-Policy": "default-src 'self'; img-src data:; style-src 'unsafe-inline'; frame-ancestors 'none'; connect-src 'self' ws://127.0.0.1:*",
                "Cache-Control": "no-store",
            },
        )

    async def stream(req):
        nonlocal busy
        if busy:
            raise web.HTTPConflict()
        busy = True
        ws = web.WebSocketResponse(max_msg_size=32768, heartbeat=12)
        session = None
        audio_task = None
        q = asyncio.Queue(16)

        async def send(kind, data):
            await ws.send_json({"kind": kind, "data": data})

        async def consume(q):
            try:
                while True:
                    pcm, rate, final = await q.get()
                    await session.pcm(pcm, rate, final)
                    if final:
                        return
            except Exception:  # noqa: BLE001 - no decoder error may keep a command alive
                await session.stop()
                await send("error", "audio_failed")

        try:
            await ws.prepare(req)
            session = make_session(send)
            await send("mode", {"name": mode, "voice": voice})
            await session.start()
            async for msg in ws:
                if msg.type == WSMsgType.BINARY:
                    if not session.speech:
                        continue
                    rate = struct.unpack_from("<I", msg.data)[0]
                    q.put_nowait((msg.data[4:], rate, False))
                elif msg.type == WSMsgType.TEXT:
                    event = msg.json()
                    op = event["op"]
                    if op == "stop":
                        await session.stop()
                    elif op == "resume" and session.paused:
                        await session.resume()
                    elif op == "approve":
                        session.approve(event["nonce"])
                    elif op == "goal" and not session.paused:
                        text = event["text"]
                        if stop_requested(text):
                            await session.stop()
                        elif text.strip():
                            await session.discard_speech()
                            session.submit(text)
                    elif op == "mic" and not session.paused:
                        if audio_task and not audio_task.done():
                            audio_task.cancel()
                        await session.listen()
                        q = asyncio.Queue(16)
                        audio_task = asyncio.create_task(consume(q))
                    elif op == "end" and session.speech:
                        q.put_nowait((b"", event["rate"], True))
                else:
                    break
        except Exception as exc:  # noqa: BLE001 - redact all provider errors at the socket boundary
            if ws.prepared and not ws.closed:
                await send("error", type(exc).__name__)
        finally:
            try:
                if audio_task:
                    audio_task.cancel()
                    await asyncio.gather(audio_task, return_exceptions=True)
                if session:
                    await session.close()
            finally:
                busy = False
        return ws

    app = web.Application(middlewares=[local])
    for path in ASSETS:
        app.router.add_get(path, asset)
    app.router.add_get("/stream", stream)
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--deepseek",
        action="store_true",
        help="send goals and frames to the official API",
    )
    parser.add_argument(
        "--window",
        nargs=2,
        type=int,
        metavar=("PID", "WINDOW_ID"),
        help="Mac window, per-action confirmation",
    )
    speech = parser.add_mutually_exclusive_group()
    speech.add_argument(
        "--asr-port", type=int, help="loopback SSH forward to the V5 WebSocket service"
    )
    parser.add_argument("--asr-language", choices=LANGUAGES, default="zh")
    speech.add_argument(
        "--vip5", nargs=3, type=Path, metavar=("CONFIG", "ASSETS", "TRUSTED_CHECKPOINT")
    )
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--port", default=18764, type=int)
    parser.add_argument(
        "--bench", type=int, help="1 to 100 practice trials, JSON to stdout"
    )
    parser.add_argument("--wav", type=Path, help="bench only, mono PCM16 WAV up to 30s")
    args = parser.parse_args()
    if args.bench is not None and (not 1 <= args.bench <= 100 or args.window):
        parser.error("benchmark requires 1 to 100 practice trials without --window")
    if args.wav and not (args.bench and (args.vip5 or args.asr_port)):
        parser.error("--wav requires --bench with --vip5 or --asr-port")
    if args.window and (not args.deepseek or min(args.window) < 1):
        parser.error("native mode requires --deepseek and a positive PID and window ID")
    key = os.environ.get("DEEPSEEK_API_KEY")
    if args.deepseek and not key:
        parser.error("DEEPSEEK_API_KEY missing")
    asr = VIP5Model(*args.vip5, args.device) if args.vip5 else None
    mode = (
        "DeepSeek · "
        + (f"Mac 窗口 {args.window[0]} / {args.window[1]}" if args.window else "练习靶")
        if args.deepseek
        else "本地模拟 · 固定点击练习靶"
    )
    if args.asr_port is not None:
        asr = RemoteASR(args.asr_port, args.asr_language)
        mode += f" · {MODEL} ({args.asr_language})"
    elif asr:
        mode += f" · VIP5 step {asr.step}"

    if args.bench:
        result = asyncio.run(
            run_benchmark(
                DeepSeek(key) if args.deepseek else Demo(), args.bench, args.wav, asr
            )
        )
        print(json.dumps({"mode": mode, **result}, ensure_ascii=False))
        if result["hits"] != args.bench:
            raise SystemExit(1)
        return

    def factory(send):
        desktop = Desktop(MacWindow(*args.window) if args.window else Practice())
        return Session(desktop, DeepSeek(key) if args.deepseek else Demo(), send, asr)

    web.run_app(
        application(factory, mode, bool(asr)),
        host="127.0.0.1",
        port=args.port,
        access_log=None,
    )


if __name__ == "__main__":
    main()
