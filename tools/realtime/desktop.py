"""Bounded training target and explicitly bound native window, same pointer bridge."""

import base64
import hashlib
import tempfile
import uuid
from dataclasses import dataclass
from io import BytesIO
from pathlib import Path

from PIL import Image, ImageDraw
from runtime.mimi_harness.computer.cua_desktop import (
    CuaBrowserRuntimeBridge,
    CuaDesktopAdapter,
)


@dataclass(frozen=True)
class Frame:
    uri: str
    size: tuple[int, int]
    digest: str
    target: tuple[int, int] | None = None


class Practice:
    native = False
    targets = ((480, 160), (150, 235), (385, 295), (230, 92))
    hits = 0
    attempts = 0

    @property
    def target(self):
        return self.targets[self.hits % len(self.targets)]

    def __call__(self, method, p):
        if method == "screenshot":
            im = Image.new("RGB", (640, 360), "#121829")
            draw = ImageDraw.Draw(im)
            draw.text(
                (24, 20),
                f"POINTER TEST    {self.hits} / {self.attempts}",
                fill="#c3cbea",
                font_size=18,
            )
            x, y = self.target
            for r, color in [(38, "#283762"), (26, "#8fa8ff"), (11, "#ffffff")]:
                draw.ellipse((x - r, y - r, x + r, y + r), fill=color)
            out = BytesIO()
            im.save(out, format="PNG")
            return {"data_base64": base64.b64encode(out.getvalue()).decode()}
        if method != "mouse_click":
            raise ValueError("practice target only supports clicks")
        x, y = self.target
        self.attempts += 1
        self.hits += int((p["x"] - x) ** 2 + (p["y"] - y) ** 2 <= 38**2)
        return {}

    def close(self):
        pass


class MacWindow:
    native = True
    target = None

    def __init__(self, pid, window_id):
        from deploy.mimi_cli.native_gui_runtime import (
            NativeGuiRuntime,
            default_local_host_environment,
        )

        if min(pid, window_id) < 1:
            raise ValueError("positive PID and window ID required")
        self.target_args = {"pid": pid, "window_id": window_id}
        self.temp = tempfile.TemporaryDirectory()
        self.runtime = NativeGuiRuntime(
            private_bin_dirs=[
                Path.home() / "Library/Application Support/Mimi/runtime/bin"
            ],
            screenshot_dir=self.temp.name,
            foreground_policy="deny",
            require_real_backend=True,
        )
        sid = uuid.uuid4().hex
        self.scope = {
            "session_id": sid,
            "environment": default_local_host_environment(sid),
        }

    def __call__(self, method, p):
        if method == "screenshot":
            action, args = "capture", dict(self.target_args, mode="vision")
        elif method == "mouse_click":
            action, args = "click", {"coordinate": [p["x"], p["y"]]}
        elif method == "keyboard_type":
            action, args = "type", {"text": p["text"]}
        elif method == "scroll":
            action, args = (
                "scroll",
                {"direction": "down" if p["dy"] > 0 else "up", "amount": abs(p["dy"])},
            )
        else:
            raise ValueError("unsupported action")
        result = self.runtime.execute(action, args, **self.scope)
        if not result.get("ok") or any(
            result["binding"].get(k) != v for k, v in self.target_args.items()
        ):
            raise RuntimeError("native target or execution failed")
        if method == "screenshot":
            path = result.get("screenshot_path")
            if path and Path(path).parent == Path(self.temp.name):
                Path(path).unlink(missing_ok=True)
            if result.get("png_b64"):
                self.last_png = result["png_b64"]
            elif not result.get("screen_unchanged") or not getattr(
                self, "last_png", None
            ):
                raise RuntimeError("empty frame")
            if hashlib.sha256(
                base64.b64decode(self.last_png)
            ).hexdigest() != result.get("screenshot_sha256"):
                raise RuntimeError("frame digest mismatch")
            return {"data_base64": self.last_png}
        return {}

    def close(self):
        try:
            self.runtime.close()
        finally:
            self.temp.cleanup()


class Desktop:
    def __init__(self, driver):
        self.driver = driver
        self.cua = CuaDesktopAdapter(
            driver_rpc=driver,
            backend_label="mac-window" if driver.native else "practice",
        )
        self.bridge = None
        self.seq = 0

    def capture(self):
        shot = self.cua.screenshot()
        if not shot.ok:
            raise RuntimeError("capture failed")
        raw = base64.b64decode(shot.data["data_base64"], validate=True)
        with Image.open(BytesIO(raw)) as image:
            size = image.size
            mime = image.get_format_mimetype()
            digest = hashlib.blake2b(image.tobytes(), digest_size=16).hexdigest()
        if not self.bridge or size != self.size:
            if self.bridge:
                raise RuntimeError("window resized; reconnect")
            self.size = size
            self.bridge = CuaBrowserRuntimeBridge(
                cua_desktop=self.cua, default_viewport=size
            )
            self.identity = {
                "authenticated": True,
                "principal": "owner",
                "profile": "default",
            }
            self.state = self.bridge.call(
                "open", {"session_id": self.cua.vnc_session.session_id}, self.identity
            )
        return Frame(
            f"data:{mime};base64," + shot.data["data_base64"],
            size,
            digest,
            self.driver.target,
        )

    def takeover(self, active):
        if self.bridge:
            self.state = self.bridge.call(
                "takeover" if active else "release", self.state, self.identity
            )

    def act(self, a):
        if a["op"] == "click":
            result = self.cua.click(a["x"], a["y"])
        elif a["op"] == "scroll":
            result = self.cua.scroll(
                dy=a["dy"], x=self.size[0] // 2, y=self.size[1] // 2
            )
        elif a["op"] == "type":
            result = self.cua.type_text(a["text"])
        else:
            raise ValueError("unsupported action")
        if not result.ok:
            raise RuntimeError("execution failed")
        batch = self.bridge.get_pointer_events(
            handle=self.state["handle"],
            generation=self.state["generation"],
            since_seq=self.seq,
            identity=self.identity,
        )
        self.seq = batch["event_seq"]
        return batch
