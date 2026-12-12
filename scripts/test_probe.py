import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


class ProbeCLI(unittest.TestCase):
    def test_color_request_and_independent_status(self):
        products = subprocess.check_output(
            ["swift", "build", "-c", "release", "--show-bin-path"], text=True
        ).strip()
        with tempfile.TemporaryDirectory() as temp:

            def run(*args, expected=0):
                result = subprocess.run(
                    [Path(products) / "Kabe", *args],
                    check=False,
                    capture_output=True,
                    text=True,
                    env={**os.environ, "KABE_DIRECTORY": temp},
                )
                self.assertEqual(result.returncode, expected, result.stderr)
                return result.stdout

            self.assertEqual(run(), "")
            for invalid in [[], ["invalid"], ["on", "extra"]]:
                run("login", *invalid, expected=64)
            for command in ("status", "on", "off"):
                run("login", command, expected=74)
            self.assertFalse(list(Path(temp).iterdir()))
            run("probe", "gray", expected=64)
            request = Path(temp, "control.json")
            self.assertFalse(request.exists())
            first = json.loads(run("probe", "coral"))
            self.assertEqual(first, json.loads(request.read_text()))
            self.assertEqual(first["color"], "coral")
            run("status", "--json", expected=74)
            observed = {"pid": 100, "contexts": 1, "request": first}
            Path(temp, "status.json").write_text(json.dumps(observed))
            second = json.loads(run("probe", "indigo"))
            self.assertNotEqual(first["id"], second["id"])
            self.assertEqual(second["color"], "indigo")
            self.assertEqual(json.loads(run("status", "--json")), observed)
            run("pause", expected=74)
            run("power", "low", expected=74)
            fixture = Path("build/loop.mp4").resolve()
            play = json.loads(run("play", fixture))
            self.assertEqual(play["video"]["name"], fixture.name)
            staged = Path(temp, play["video"]["id"] + ".mp4")
            self.assertEqual(staged.read_bytes(), fixture.read_bytes())
            poster = Path(str(staged) + ".png")
            image = poster.read_bytes()
            self.assertTrue(image.startswith(b"\x89PNG"))
            self.assertEqual(int.from_bytes(image[16:20], "big"), 640)
            self.assertEqual(int.from_bytes(image[20:24], "big"), 360)
            self.assertFalse(play["paused"])
            self.assertEqual(play["coverageThreshold"], 90)
            self.assertEqual(play["powerPolicy"], "low")
            legacy = play.copy()
            del legacy["powerPolicy"]
            request.write_text(json.dumps(legacy))
            self.assertEqual(json.loads(run("resume"))["powerPolicy"], "low")
            play = json.loads(request.read_text())
            bad = Path(temp, "invalid.mp4")
            bad.write_text("invalid")
            run("play", bad, expected=74)
            run("play", Path(temp, "missing.mov"), expected=74)
            self.assertEqual(json.loads(request.read_text()), play)
            self.assertEqual(set(Path(temp).glob("*.mp4")), {staged, bad})
            pause = json.loads(run("pause"))
            self.assertTrue(pause["paused"])
            self.assertEqual(pause["video"], play["video"])
            for invalid in ("0", "101", "x", "-1"):
                run("coverage", invalid, expected=64)
                self.assertEqual(json.loads(request.read_text()), pause)
            adjusted = json.loads(run("coverage", "82"))
            self.assertTrue(adjusted["paused"])
            self.assertEqual(adjusted["coverageThreshold"], 82)
            self.assertEqual(adjusted["video"], play["video"])
            for mode in ("off", "low", "battery"):
                result = json.loads(run("power", mode))
                self.assertEqual(result, adjusted | {"id": result["id"], "powerPolicy": mode})
                self.assertNotEqual(result["id"], adjusted["id"])
            for invalid in ([], ["invalid"], ["off", "extra"]):
                run("power", *invalid, expected=64)
                self.assertEqual(json.loads(request.read_text()), result)
            resume = json.loads(run("resume"))
            self.assertEqual(resume["powerPolicy"], "battery")
            self.assertEqual(resume["coverageThreshold"], 82)
            self.assertFalse(resume["paused"])
            self.assertEqual(resume["video"], play["video"])
            self.assertEqual(len({play["id"], pause["id"], resume["id"]}), 3)
            self.assertEqual(poster.read_bytes(), image)
            self.assertEqual(list(Path(temp).glob("*.png")), [poster])
            run("probe", "indigo")
            self.assertFalse(poster.exists())
            self.assertFalse(staged.exists())
            self.assertTrue(fixture.exists())
            self.assertEqual(json.loads(run("play", fixture))["powerPolicy"], "battery")
