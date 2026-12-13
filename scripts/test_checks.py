import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import bundle
import check_structure


class CheckTests(unittest.TestCase):
    def test_rejects_shared_swiftpm_directories(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            outside = root / "shared"
            outside.mkdir()
            with self.assertRaisesRegex(ValueError, "Keep SwiftPM products"):
                check_structure.local_build(root, outside)
            (root / ".build").symlink_to(outside)
            with self.assertRaisesRegex(ValueError, "Keep SwiftPM products"):
                check_structure.local_build(root, root / ".build")

    @classmethod
    def setUpClass(cls):
        cls.package = json.loads(
            subprocess.check_output(["swift", "package", "describe", "--type", "json"])
        )

    def test_stale_companion_cannot_satisfy_a_renamed_or_remapped_product(self):
        products = self.package["products"]
        for changes in ({"name": "KabeDev"}, {"targets": ["KabeWallpaperExtension"]}):
            changed = [p | changes if p["name"] == "Kabe" else p for p in products]
            with self.assertRaisesRegex(ValueError, "Restore SwiftPM executable products"):
                check_structure.check_products(changed)

    def test_core_rejects_target_dependencies_and_framework_imports(self):
        targets = [dict(t) for t in self.package["targets"]]
        core = next(t for t in targets if t["name"] == "KabeCore")
        core["target_dependencies"] = ["KabeWallpaperKit"]
        with self.assertRaisesRegex(ValueError, "KabeCore must depend"):
            check_structure.check(targets)
        core["target_dependencies"] = []
        with tempfile.TemporaryDirectory() as temp:
            core.update(path=temp, sources=["Policy.swift"])
            for condition in ("DEBUG", "!DEBUG", "Xcode", "FEATURE"):
                with self.subTest(condition=condition):
                    (Path(temp) / "Policy.swift").write_text(
                        f"#if {condition}\nimport AppKit\n#endif\n"
                    )
                    with self.assertRaisesRegex(
                        ValueError, "Move framework imports out of KabeCore: AppKit"
                    ):
                        check_structure.check(targets)

    def test_extension_cannot_import_core_transitively(self):
        targets = [dict(t) for t in self.package["targets"]]
        extension = next(t for t in targets if t["name"] == "KabeWallpaperExtension")
        with tempfile.TemporaryDirectory() as temp:
            extension.update(path=temp, sources=["Extension.swift"])
            (Path(temp) / "Extension.swift").write_text("import struct KabeCore.Playback\n")
            with self.assertRaisesRegex(ValueError, "KabeWallpaperExtension.*KabeCore"):
                check_structure.check(targets)

    def test_swift_main_is_not_an_extension_entry_point(self):
        with self.assertRaisesRegex(ValueError, "_NSExtensionMain"):
            bundle.verify_entry(bundle.OUTPUT / "Kabe.app/Contents/MacOS/Kabe")

    def test_archive_and_notice(self):
        with tempfile.TemporaryDirectory(dir=bundle.OUTPUT) as temp:
            subprocess.run(["ditto", "-x", "-k", "build/Kabe.zip", temp], check=True)
            app = Path(temp) / "Kabe.app"
            self.assertEqual(
                (app / "Contents/Resources/Aerial-MIT.txt").read_bytes(),
                Path("LICENSES/Aerial-MIT.txt").read_bytes(),
            )
            subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
            for name in ("Kabe", "KabeWallpaperExtension"):
                path = Path("Contents/MacOS") / name
                relative = path if name == "Kabe" else bundle.extension(Path(".")) / path
                self.assertEqual(
                    (app / relative).read_bytes(),
                    (bundle.OUTPUT / app.name / relative).read_bytes(),
                )

    def test_install_replaces_existing_bundle_and_rejects_unsafe_targets(self):
        with tempfile.TemporaryDirectory(dir=bundle.OUTPUT) as temp:
            home = Path(temp).absolute()
            apps = home / "Applications"
            apps.mkdir()
            target = apps / "Kabe.app"
            invalid = home / "invalid.zip"
            invalid.write_bytes(b"invalid")
            archive = Path("build/Kabe.zip").resolve()

            def run_install(zip_path, expected=0):
                result = subprocess.run(
                    ["bash", "scripts/install.sh", zip_path],
                    check=False,
                    env={**os.environ, "HOME": str(home), "KABE_INSTALL_SKIP_LAUNCH": "1"},
                    capture_output=True,
                    text=True,
                )
                if expected == 0:
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0)
                return result

            target.write_text("not-a-bundle")
            self.assertIn("non-bundle", run_install(invalid, expected=1).stderr)
            self.assertEqual(target.read_text(), "not-a-bundle")
            target.unlink()

            target.symlink_to("missing")
            self.assertIn("real Kabe.app", run_install(invalid, expected=1).stderr)
            target.unlink()

            run_install(invalid, expected=1)
            self.assertEqual(list(apps.iterdir()), [])

            # Clean initial install does not reload WallpaperAgent.
            self.assertNotIn("Reloading WallpaperAgent", run_install(archive, expected=0).stdout)
            marker = target / "Contents/stale-marker"
            marker.write_text("old")
            # Reinstall while Kabe is not active in Index.plist skips WallpaperAgent reload.
            self.assertNotIn("Reloading WallpaperAgent", run_install(archive, expected=0).stdout)
            self.assertFalse(marker.exists())
            subprocess.run(["codesign", "--verify", "--deep", "--strict", target], check=True)

            # Reinstall while Kabe is active in Index.plist triggers WallpaperAgent reload.
            store = home / "Library/Application Support/com.apple.wallpaper/Store/Index.plist"
            store.parent.mkdir(parents=True)
            store.write_bytes(plistlib.dumps({"Provider": "com.zillydev.kabe.wallpaper"}))
            self.assertIn("Reloading WallpaperAgent", run_install(archive, expected=0).stdout)

            # HOME paths containing spaces install and reinstall cleanly.
            spaced_home = home / "User With Spaces"
            spaced_home.mkdir()
            result = subprocess.run(
                ["bash", "scripts/install.sh", archive],
                check=False,
                env={**os.environ, "HOME": str(spaced_home), "KABE_INSTALL_SKIP_LAUNCH": "1"},
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            subprocess.run(
                ["codesign", "--verify", "--deep", "--strict", spaced_home / "Applications/Kabe.app"],
                check=True,
            )

    def test_generated_bundle_contract(self):
        app = bundle.OUTPUT / "Kabe.app"
        child = app / "Contents/Extensions/KabeWallpaperExtension.appex"
        for artifact, identifier, kind, rights in (
            (app, "com.zillydev.kabe", "APPL", {}),
            (
                child,
                "com.zillydev.kabe.wallpaper",
                "XPC!",
                {
                    "com.apple.security.app-sandbox": True,
                    "com.apple.security.temporary-exception.files.absolute-path.read-write": [
                        "/Users/Shared/Kabe/"
                    ],
                },
            ),
        ):
            info = plistlib.loads((artifact / "Contents/Info.plist").read_bytes())
            self.assertEqual(info["CFBundleIdentifier"], identifier)
            self.assertEqual(info["CFBundlePackageType"], kind)
            if artifact == child:
                self.assertEqual(
                    info["EXAppExtensionAttributes"]["EXExtensionPointIdentifier"],
                    "com.apple.wallpaper",
                )
            self.assertEqual(bundle.entitlements(artifact), rights)

    def test_bundle_rejects_invalid_artifacts(self):
        products = Path(
            subprocess.check_output(
                ["swift", "build", "-c", "release", "--show-bin-path"], text=True
            ).strip()
        )
        with tempfile.TemporaryDirectory(dir=bundle.OUTPUT) as temp:
            app = Path(temp) / "Kabe.app"
            shutil.copytree(bundle.OUTPUT / app.name, app)
            contents = bundle.extension(app) / "Contents"
            info = contents / "Info.plist"
            original = plistlib.loads(info.read_bytes())
            for key, bad, message in [
                ("EXAppExtensionAttributes", {}, "Set the extension point"),
                ("LSMinimumSystemVersion", "27.0", "minimum OS"),
            ]:
                info.write_bytes(plistlib.dumps(original | {key: bad}))
                with self.assertRaisesRegex(ValueError, message):
                    bundle.verify(app, products)
            info.write_bytes(plistlib.dumps(original))
            binary = contents / "MacOS/KabeWallpaperExtension"
            binary.chmod(0o644)
            with self.assertRaisesRegex(ValueError, "executable"):
                bundle.verify(app, products)
            shutil.copy(app / "Contents/MacOS/Kabe", binary)
            with self.assertRaisesRegex(ValueError, "SwiftPM product"):
                bundle.verify(app, products)
