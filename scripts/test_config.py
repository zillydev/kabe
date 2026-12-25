import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
import uuid
from pathlib import Path


class ConfigSyncCLI(unittest.TestCase):
    def test_config_sync_staging_and_preservation(self):
        products = subprocess.check_output(
            ["swift", "build", "-c", "release", "--show-bin-path"], text=True
        ).strip()
        fixture = Path("build/loop.mp4").resolve()
        with tempfile.TemporaryDirectory() as temp:
            shared = Path(temp) / "shared"
            config = Path(temp) / "config.json"

            def run(*args, expected=0):
                result = subprocess.run(
                    [Path(products) / "Kabe", *args],
                    check=False,
                    capture_output=True,
                    text=True,
                    env={
                        **os.environ,
                        "KABE_DIRECTORY": str(shared),
                        "KABE_CONFIG": str(config),
                    },
                )
                self.assertEqual(result.returncode, expected, result.stderr)
                return result

            # Isolated bare run exits cleanly without creating files.
            self.assertEqual(run().stdout, "")
            self.assertFalse(shared.exists())

            # Old CLI subcommands are rejected with a pointer to config.json.
            for legacy in (["play", str(fixture)], ["pause"], ["status", "--json"], ["probe", "coral"]):
                res = run(*legacy, expected=64)
                self.assertIn("config.json", res.stderr)

            # Login registration refuses to run from a checkout / isolated directory.
            run("--enable-login", expected=74)

            # Missing config file leaves control.json absent.
            run("--sync-once")
            control = shared / "control.json"
            self.assertFalse(control.exists())

            # Valid minimal config stages movie + 640x360 poster and defaults policy/threshold.
            config.write_text(json.dumps({"video": str(fixture)}))
            run("--sync-once")
            first = json.loads(control.read_text())
            self.assertEqual(first["video"]["name"], fixture.name)
            self.assertEqual(first["coverageThreshold"], 90)
            self.assertEqual(first["powerPolicy"], "low")
            staged = shared / (first["video"]["id"] + ".mp4")
            poster = shared / (first["video"]["id"] + ".mp4.png")
            self.assertEqual(staged.read_bytes(), fixture.read_bytes())
            image = poster.read_bytes()
            self.assertTrue(image.startswith(b"\x89PNG"))
            self.assertEqual(int.from_bytes(image[16:20], "big"), 640)
            self.assertEqual(int.from_bytes(image[20:24], "big"), 360)

            # Re-syncing identical config is a no-op (same request ID).
            run("--sync-once")
            self.assertEqual(json.loads(control.read_text()), first)

            # Updating threshold and power policy preserves the staged video without copying.
            config.write_text(
                json.dumps(
                    {"video": str(fixture), "coverage_threshold": 82, "power_policy": "battery"}
                )
            )
            run("--sync-once")
            updated = json.loads(control.read_text())
            self.assertNotEqual(updated["id"], first["id"])
            self.assertEqual(updated["video"], first["video"])
            self.assertEqual(updated["coverageThreshold"], 82)
            self.assertEqual(updated["powerPolicy"], "battery")
            self.assertEqual(list(shared.glob("*.mp4")), [staged])
            self.assertEqual(list(shared.glob("*.png")), [poster])

            # Malformed configs and bad movies fail cleanly without touching the active selection.
            bad_movie = Path(temp) / "invalid.mp4"
            bad_movie.write_text("not a movie")
            for broken in (
                "{broken",
                json.dumps({"video": str(fixture), "coverage_threshold": 0}),
                json.dumps({"video": str(fixture), "coverage_threshold": 101}),
                json.dumps({"video": str(fixture), "power_policy": "always"}),
                json.dumps({"video": str(fixture), "powerPolicy": "off"}),
                json.dumps({"video": str(bad_movie)}),
                json.dumps({"video": str(Path(temp) / "missing.mov")}),
            ):
                config.write_text(broken)
                run("--sync-once", expected=74)
                self.assertEqual(json.loads(control.read_text()), updated)
                self.assertEqual(list(shared.glob("*.mp4")), [staged])

            # Copies cut short by a killed companion go on the next sync. Other files stay.
            leftovers = [
                shared / name
                for name in (
                    f"{uuid.uuid4()}.mp4",
                    f"{str(uuid.uuid4()).upper()}.mov",
                    f"{uuid.uuid4()}.mp4.png",
                )
            ]
            others = [
                shared / name
                for name in ("diagnostics", "holiday.mp4", "preview.png", f"{uuid.uuid4()}.txt")
            ]
            for path in leftovers + others:
                path.write_bytes(b"partial")
            os.chflags(leftovers[0], stat.UF_IMMUTABLE)
            # Kabe only stages regular files, so a folder or link with a staged name is the user's.
            folder = shared / f"{uuid.uuid4()}.mov"
            folder.mkdir()
            (folder / "keep.txt").write_text("keep")
            link = shared / f"{uuid.uuid4()}.mp4"
            link.symlink_to(fixture)
            others += [folder / "keep.txt", link]
            valid = json.dumps(
                {"video": str(fixture), "coverage_threshold": 82, "power_policy": "battery"}
            )

            # An unreadable selection may still name a movie in use, so nothing is removed.
            config.write_text(json.dumps({"video": str(Path(temp) / "missing.mov")}))
            control.write_text("{broken")
            run("--sync-once", expected=74)
            self.assertTrue(all(path.exists() for path in [*leftovers, *others, staged, poster]))

            control.write_text(json.dumps(updated))
            config.write_text(valid)
            run("--sync-once")
            self.assertEqual(json.loads(control.read_text()), updated)
            self.assertEqual([path for path in leftovers if path.exists()], [])
            self.assertTrue(all(path.exists() for path in [*others, staged, poster]))
            shutil.rmtree(folder)
            link.unlink()

            # A movie chosen from inside the shared folder is a source, never a leftover.
            inside = shared / f"{uuid.uuid4()}.mp4"
            shutil.copyfile(fixture, inside)
            config.write_text(json.dumps({"video": str(inside)}))
            run("--sync-once")
            run("--sync-once")
            self.assertTrue(inside.exists())
            inside.unlink()

            # The same holds for a link chosen there, whose target has another name.
            link.symlink_to(fixture)
            config.write_text(json.dumps({"video": str(link)}))
            run("--sync-once")
            run("--sync-once")
            self.assertTrue(link.is_symlink())
            link.unlink()
            config.write_text(valid)
            run("--sync-once")
            updated = json.loads(control.read_text())
            staged = shared / (updated["video"]["id"] + ".mp4")
            poster = shared / (updated["video"]["id"] + ".mp4.png")
            self.assertEqual(set(shared.glob("*.mp4")), {staged, shared / "holiday.mp4"})

            # Leftovers go before the next copy starts, so they can't fill the disk it needs.
            leftovers[0].write_bytes(b"partial")
            config.write_text(json.dumps({"video": str(bad_movie)}))
            run("--sync-once", expected=74)
            self.assertFalse(leftovers[0].exists())
            self.assertEqual(json.loads(control.read_text()), updated)
            self.assertTrue(staged.exists())
            (shared / "holiday.mp4").unlink()

            # Switching to a second movie stages it and cleans up the previous staged files.
            second_movie = Path(temp) / "second.mp4"
            shutil.copyfile(fixture, second_movie)
            config.write_text(
                json.dumps({"video": str(second_movie), "power_policy": "off"})
            )
            run("--sync-once")
            switched = json.loads(control.read_text())
            self.assertNotEqual(switched["video"]["id"], updated["video"]["id"])
            self.assertEqual(switched["video"]["name"], "second.mp4")
            self.assertEqual(switched["powerPolicy"], "off")
            self.assertFalse(staged.exists())
            self.assertFalse(poster.exists())
            new_staged = shared / (switched["video"]["id"] + ".mp4")
            self.assertTrue(new_staged.exists())
            self.assertTrue(Path(str(new_staged) + ".png").exists())
