import argparse
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from . import vision_matrix as vm


class Matrix(unittest.IsolatedAsyncioTestCase):
    def test_plan(self):
        arms = [vm.arm("FPS=60"), vm.arm("EDGE=0,API=responses")]
        rows = vm.plan(arms, 10, 11)
        self.assertEqual(len(rows), 20)
        self.assertEqual([r["arm"] for r in rows[:4]], [1, 2, 2, 1])
        self.assertEqual([r["seed"] for r in rows[:4]], [11, 11, 12, 12])
        self.assertEqual(vm.arm("EDGE=4096"), {"MIMI_RT_EDGE":"4096"})
        for bad in ("EDGE=-1", "QUALITY=101", "KEY=x", "FPS=30,FPS=60"):
            with self.assertRaises(argparse.ArgumentTypeError):
                vm.arm(bad)
        with self.assertRaises(ValueError):
            vm.plan(arms, 11, 0)
        with patch("builtins.print"), patch.object(vm, "run_trials") as run:
            self.assertEqual(vm.main(["--arm", "FPS=30", "--arm", "FPS=60"]), 0)
            run.assert_not_called()

    async def test_failure(self):
        rows = vm.plan([vm.arm("FPS=30"), vm.arm("FPS=60")], 2, 0)
        with tempfile.TemporaryDirectory() as tmp, patch.object(vm, "run_trials") as run:
            out = Path(tmp) / "new"
            run.side_effect = [[dict(status="PASS", l2_hits=1)],
                               [dict(status="FAIL", error="takeover")]]
            self.assertEqual(await vm.execute(rows, "", None, None, out), 1)
            saved = json.loads((out / "matrix.json").read_text())
            self.assertEqual(saved[1]["error"], "takeover")
            self.assertEqual(saved[2]["status"], "NOT_RUN")
            with self.assertRaises(FileExistsError):
                await vm.execute(rows, "", None, None, out)

    def test_lease_cli(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(vm, "run_trials") as run, \
                patch.object(vm.sys, "stdin") as stdin:
            run.return_value = [dict(status="PASS", l2_hits=1)]
            self.assertEqual(vm.main(["--execute", "--key-lease", "--arm", "BUFFER=retain",
                                      "--arm", "BUFFER=pool", "--app", "/app", "--target",
                                      "/target", "--out", tmp + "/new"]), 0)
            stdin.isatty.assert_not_called()
            self.assertEqual(run.await_args_list[0].kwargs["overrides"]["MIMI_RT_BUFFER"], "retain")
            for call in run.await_args_list:
                self.assertIsNone(call.args[0])
                self.assertTrue(call.kwargs["key_lease"])
