"""Check the SwiftPM target graph and the compiler's view of Core imports."""

import json
import re
import subprocess
from pathlib import Path

PRODUCTS = {"Kabe": "KabeApp", "KabeWallpaperExtension": "KabeWallpaperExtension"}
DEPENDENCIES = {
    "KabeCore": set(),
    "KabeWallpaperKit": {"KabeCore"},
    "KabeApp": {"KabeCore"},
    "KabeWallpaperExtension": {"KabeWallpaperKit"},
}


def local_build(root, output):
    scratch = root / ".build"
    if scratch.is_symlink() or not output.resolve().is_relative_to(scratch):
        raise ValueError(f"Keep SwiftPM products inside this checkout's {scratch}")


def check_products(products):
    executables = {p["name"]: p["targets"] for p in products if "executable" in p["type"]}
    if executables != {name: [target] for name, target in PRODUCTS.items()}:
        raise ValueError(f"Restore SwiftPM executable products before packaging: {PRODUCTS}")


def check(targets):
    production = {t["name"]: t for t in targets if t["type"] != "test"}
    if production.keys() != DEPENDENCIES.keys():
        raise ValueError(
            f"Keep production targets aligned with the architecture: {sorted(DEPENDENCIES)}"
        )
    for name, expected in DEPENDENCIES.items():
        target = production[name]
        kind = "executable" if name in PRODUCTS.values() else "library"
        if target["type"] != kind:
            raise ValueError(f"{name} must be a SwiftPM {kind}")
        if set(target.get("target_dependencies", [])) != expected or target.get(
            "product_dependencies"
        ):
            raise ValueError(f"{name} must depend only on {sorted(expected)}")
        # Include inactive branches without guessing SwiftPM's platform and feature defines.
        source = "\n".join((Path(target["path"]) / f).read_text() for f in target["sources"])
        source = re.sub(r"(?m)^[ \t]*#(?:if|elseif|else|endif)\b.*", "", source)
        imports = set(
            subprocess.check_output(
                ["swiftc", "-frontend", "-emit-imported-modules", "-swift-version", "6", "-"],
                text=True,
                input=source,
            ).split()
        )
        if name == "KabeCore" and imports:
            raise ValueError(
                f"Move framework imports out of KabeCore: {', '.join(sorted(imports))}"
            )
        forbidden = imports.intersection(production) - expected
        if forbidden:
            raise ValueError(f"{name} cannot directly import {sorted(forbidden)}")


def main():
    root = Path.cwd()
    local_build(root, root / ".build")
    for config in ("debug", "release"):
        path = subprocess.check_output(
            ["swift", "build", "-c", config, "--show-bin-path"], text=True
        )
        local_build(root, Path(path.strip()))
    package = json.loads(
        subprocess.check_output(["swift", "package", "describe", "--type", "json"])
    )
    check_products(package["products"])
    check(package["targets"])


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        raise SystemExit(str(error)) from error
