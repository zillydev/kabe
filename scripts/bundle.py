"""Assemble and verify a development bundle without launching or registering it."""

import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

OUTPUT = Path("build/Kabe.noindex")
EXTENSION = "KabeWallpaperExtension"
IDENTIFIER = "com.zillydev.kabe"
POINT = "com.apple.wallpaper"
SANDBOX = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.temporary-exception.files.absolute-path.read-write": [
        "/Users/Shared/Kabe/"
    ],
}


def extension(app):
    return app / "Contents/Extensions" / f"{EXTENSION}.appex"


def assemble(bundle, binaries, name, identifier, kind, **attributes):
    contents = bundle / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    shutil.copy(binaries / name, contents / "MacOS" / name)
    info = dict(
        CFBundleName=name,
        CFBundleExecutable=name,
        CFBundleIdentifier=identifier,
        CFBundlePackageType=kind,
        CFBundleShortVersionString="0.1.0",
        CFBundleVersion="1",
        LSMinimumSystemVersion="26.0",
        **attributes,
    )
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))


def entitlements(bundle):
    raw = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", bundle])
    return plistlib.loads(raw) if raw else {}


def executable_uuid(path):
    if path.is_symlink() or not path.is_file() or not os.access(path, os.X_OK):
        raise ValueError(f"Expected a regular executable at {path}")
    headers = subprocess.check_output(["otool", "-arch", "arm64", "-hv", "-l", path], text=True)
    uuid = re.search(r"^\s*uuid ([\dA-Fa-f-]{36})$", headers, re.MULTILINE)
    if not uuid or not re.search(r"^MH_MAGIC_64\s+ARM64\b.*\bEXECUTE\b", headers, re.MULTILINE):
        raise ValueError(f"Build an arm64 Mach-O executable for {path}")
    if not re.search(r"platform MACOS\s+minos 26\.0\b", headers):
        raise ValueError(f"Set the minimum OS for {path} to macOS 26.0")
    return uuid.group(1)


def verify_entry(path):
    headers = subprocess.check_output(["otool", "-arch", "arm64", "-l", "-Iv", path], text=True)
    text = re.search(r"segname __TEXT\s+vmaddr (0x[0-9a-f]+)\s+vmsize \S+\s+fileoff 0\b", headers)
    entry = re.search(r"entryoff (\d+)", headers)
    stub = re.search(r"^(0x[0-9a-f]+)\s+\d+\s+_NSExtensionMain$", headers, re.MULTILINE)
    if not (text and entry and stub and int(text[1], 16) + int(entry[1]) == int(stub[1], 16)):
        raise ValueError(
            "Link the wallpaper extension with -e _NSExtensionMain for ExtensionKit startup"
        )


def verify(app, binaries):
    child = extension(app)
    for bundle, name, identifier, kind in [
        (child, EXTENSION, IDENTIFIER + ".wallpaper", "XPC!"),
        (app, "Kabe", IDENTIFIER, "APPL"),
    ]:
        contents = bundle / "Contents"
        info = plistlib.loads((contents / "Info.plist").read_bytes())
        if (
            info.get("CFBundleIdentifier"),
            info.get("CFBundleExecutable"),
            info.get("CFBundlePackageType"),
        ) != (identifier, name, kind):
            raise ValueError(
                f"Check identity, executable and package type in {contents}/Info.plist"
            )
        if bundle == child:
            point = info.get("EXAppExtensionAttributes", {}).get("EXExtensionPointIdentifier")
            if point != POINT:
                raise ValueError(f"Set the extension point to {POINT}")
        elif info.get("LSUIElement") is not True:
            raise ValueError("Set LSUIElement for the silent companion")
        if info.get("LSMinimumSystemVersion") != "26.0":
            raise ValueError(f"Set the minimum OS to 26.0 in {contents}/Info.plist")
        if executable_uuid(contents / "MacOS" / name) != executable_uuid(binaries / name):
            raise ValueError(f"Package {name} from its matching SwiftPM product")
        if bundle == child:
            verify_entry(contents / "MacOS" / name)
        subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
        signature = subprocess.check_output(["codesign", "-dv", bundle], stderr=subprocess.STDOUT)
        if f"Identifier={identifier}".encode() not in signature.splitlines():
            raise ValueError(f"Sign {bundle.name} using its bundle identifier {identifier}")
        if (
            not re.search(rb"^CodeDirectory .*flags=.*\bruntime\b", signature, re.MULTILINE)
            or b"Signature=adhoc" not in signature.splitlines()
        ):
            raise ValueError(f"Sign {bundle.name} ad hoc with hardened runtime")
        if entitlements(bundle) != (SANDBOX if bundle == child else {}):
            raise ValueError("Check the wallpaper sandbox and its directory exception")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)


def build(binaries):
    if OUTPUT.resolve() != Path.cwd() / OUTPUT:
        raise ValueError("Keep the build directory inside this checkout without symlinks")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUTPUT) as temp:
        app = Path(temp) / "Kabe.app"
        assemble(app, binaries, "Kabe", IDENTIFIER, "APPL", LSUIElement=True)
        assemble(
            extension(app),
            binaries,
            EXTENSION,
            IDENTIFIER + ".wallpaper",
            "XPC!",
            EXAppExtensionAttributes={"EXExtensionPointIdentifier": POINT},
        )
        resources = app / "Contents/Resources"
        resources.mkdir()
        shutil.copy("LICENSES/Aerial-MIT.txt", resources)
        entitlements = Path(temp) / "sandbox.plist"
        entitlements.write_bytes(plistlib.dumps(SANDBOX))
        sign = ["codesign", "--force", "--sign", "-", "--options", "runtime"]
        subprocess.run([*sign, "--entitlements", entitlements, extension(app)], check=True)
        subprocess.run([*sign, app], check=True)
        verify(app, binaries)
        destination = OUTPUT / app.name
        previous = Path(temp) / "previous.app"
        if destination.exists():
            destination.rename(previous)
        try:
            app.rename(destination)
        except OSError:
            if previous.exists():
                previous.rename(destination)
            raise
        print(f"Verified {destination.absolute()}")


def package():
    with tempfile.TemporaryDirectory(dir=OUTPUT) as temp:
        archive = Path(temp) / "Kabe.zip"
        subprocess.run(
            ["ditto", "-c", "-k", "--keepParent", OUTPUT / "Kabe.app", archive], check=True
        )
        archive.replace(OUTPUT.parent / archive.name)


if __name__ == "__main__":
    build(Path(sys.argv[1]))
