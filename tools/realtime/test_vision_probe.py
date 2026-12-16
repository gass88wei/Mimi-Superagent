import base64
import io
import json
import unittest
from unittest.mock import MagicMock, patch

from tools.realtime import vision_probe as probe


ACTION = '{"op":"click","x":160,"y":120}'


class ProbeTests(unittest.TestCase):
    def exercise(self, chat=True, suffix="", delete_error=False, upload_error=False):
        client = MagicMock()
        client.__enter__.return_value = client
        upload = client.post.return_value
        upload.status_code = 200
        upload.json.return_value = {"id": "private-id"}
        if upload_error:
            upload.raise_for_status.side_effect = ValueError("private-id")
        delete = client.delete.return_value
        delete.status_code = 204
        if delete_error:
            delete.raise_for_status.side_effect = ValueError("private-id")
        stream = client.stream.return_value.__enter__.return_value
        stream.status_code = 200
        events = []
        for chunk in [ACTION[:8], ACTION[8:], suffix]:
            if chat:
                events.append({"choices": [{"delta": {"content": chunk}}]})
            else:
                events.append({"type": "response.output_text.delta", "delta": chunk})
        usage = {"total_tokens": 42, "id": "private-id"}
        events.append({"usage": usage} if chat else
                      {"type": "response.completed", "response": {"usage": usage}})
        stream.iter_lines.return_value = ["data: " + json.dumps(e) for e in events] + ["data: [DONE]"]
        factory = MagicMock(return_value=client)
        rows = probe.suite(factory, chat, "direct", 1)
        self.assertEqual(factory.call_count, 3)
        self.assertNotIn("private-id", json.dumps(rows))
        if upload_error:
            client.delete.assert_not_called()
        else:
            client.delete.assert_called_once_with("/files/private-id")
        return rows, client

    def test_matrix(self):
        for chat in (True, False):
            rows, client = self.exercise(chat)
            self.assertTrue(all(r["ok"] and r["total_tokens"] == 42 for r in rows))
            self.assertGreaterEqual(rows[-2]["inclusive_ttft"], rows[-2]["upload_seconds"])
            self.assertGreaterEqual(rows[-1]["pair_elapsed"], rows[-1]["elapsed"])
            self.assertLessEqual(rows[0]["ttft"], rows[0]["action_seconds"])
            parts = [c.kwargs["json"]["messages" if chat else "input"][0]["content"]
                     for c in client.stream.call_args_list]
            cases = [1, 2, 3, 4, 9, 7, 7] if chat else [5, 6, 10, 8, 8]
            self.assertEqual([r["case"] for r in rows], [f"A{i}" for i in cases])
            for case, row, content in zip(cases[:-2], rows[:-2], parts[:-2]):
                fmt = {2: "jpeg", 3: "webp"}.get(case, "png")
                self.assertEqual(len(content), 3 if case in (9, 10) else 2)
                for image in content[1:]:
                    ref = image["image_url"] if chat else image
                    self.assertEqual(ref.get("detail"), "low" if case in (4, 6) else None)
                    header, data = ref["url" if chat else "image_url"].split(",")
                    self.assertEqual(header, f"data:image/{fmt};base64")
                    raw = base64.b64decode(data, validate=True)
                    self.assertEqual(row["image_bytes"], len(raw) * (len(content) - 1))
                    with probe.Image.open(io.BytesIO(raw)) as decoded:
                        self.assertEqual(decoded.format, fmt.upper())
                        self.assertEqual(decoded.size, (320, 240))
                        self.assertGreater(decoded.getpixel((160, 120))[0], 240)
            self.assertEqual(parts[-2], parts[-1])
            self.assertEqual(parts[-1][-1], {"type": "file" if chat else "input_image",
                                             "file_id": "private-id"})
            client.post.assert_called_once_with("/files", data={
                "purpose": "user_data", "expires_after[anchor]": "created_at",
                "expires_after[seconds]": "3600"},
                files={"file": ("square.png", probe.PNG, "image/png")})

    def test_budget(self):
        out = io.StringIO()
        with patch("sys.argv", ["probe", "--route", "both", "--rounds", "2"]), patch("sys.stdout", out):
            self.assertEqual(probe.main(), 0)
        plan = json.loads(out.getvalue())
        self.assertEqual(len(plan["cases"]), 12)
        self.assertEqual(plan["max_generations"], 48)
        self.assertEqual(plan["uploads"], 8)
        self.assertEqual(plan["max_output_tokens"], 48 * 256)

    def test_stdin_redaction(self):
        out = io.StringIO()
        http = MagicMock()
        http.Client.side_effect = ValueError("fixture-only")
        with patch("sys.argv", ["probe", "--live"]), patch("sys.stdout", out), \
                patch("sys.stdin", io.StringIO("fixture-only\n")), \
                patch.dict("sys.modules", {"httpx": http}):
            self.assertEqual(probe.main(), 1)
        self.assertEqual(http.Client.call_args.kwargs["headers"]["Authorization"],
                         "Bearer fixture-only")
        self.assertNotIn("fixture-only", out.getvalue())
        self.assertEqual(len(out.getvalue().splitlines()), 12)

    def test_failure_cleanup(self):
        rows, _ = self.exercise(suffix="extra", delete_error=True)
        self.assertFalse(any(r["ok"] for r in rows))
        self.assertTrue(rows[-1]["cleanup_error"])
        rows, _ = self.exercise(upload_error=True)
        self.assertEqual(rows[-1]["error"], "skipped")

    def test_interrupted(self):
        client = MagicMock()
        client.stream.return_value.__enter__.return_value.iter_lines.return_value = [
            "data: " + json.dumps({"choices": [{"delta": {"content": ACTION}}]})]
        with self.assertRaises(ValueError):
            probe.infer(client, True, {}, {})

    def test_validation(self):
        for value in ["true", "160.0", "200", '160,"x":160']:
            self.assertFalse(probe.valid(ACTION.replace("160", value)))
