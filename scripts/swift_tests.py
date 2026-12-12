"""Require the critical Swift tests to run, including on incremental builds."""

import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

REQUIRED = {
    "KabeAppTests.loginDecisions()",
    "KabeWallpaperKitTests.snapshotWireAndCrop()",
    "KabeWallpaperKitTests.pausedMovieSnapshot()",
    "KabeAppTests.internalCapacityOnly()",
    "KabeAppTests.nativePowerSnapshot()",
    "KabeCoreTests.batteryPolicyMatrix()",
    "KabeCoreTests.powerHoldsComposeWithDesktopPauses()",
    "KabeCoreTests.everyDisplayMustBeCovered()",
    "KabeCoreTests.unionMatchesPixels()",
    "KabeCoreTests.desktopPausesAreIndependent()",
    "KabeCoreTests.everyCombinationRespectsPlaybackPolicy()",
    "KabeCoreTests.lockRestoresDesktopPauses()",
    "KabeWallpaperKitTests.wallpaperHostABI()",
    "KabeWallpaperKitTests.remoteRenderingContext()",
    "KabeWallpaperKitTests.twoColorLifecycle()",
    "KabeWallpaperKitTests.continuousTimestamps()",
    "KabeWallpaperKitTests.moviePlayback()",
    "KabeWallpaperKitTests.wallpaperVideoLifecycle()",
}


def check(report):
    passed = {
        f"{case.get('classname')}.{case.get('name')}"
        for case in report.iter("testcase")
        if not any(result.tag in {"skipped", "failure", "error"} for result in case)
    }
    if missing := REQUIRED - passed:
        raise ValueError("Restore and run required Swift tests: " + ", ".join(sorted(missing)))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        xml = Path(temp) / "results.xml"
        subprocess.run([*sys.argv[1:], "--xunit-output", xml], check=True)
        try:
            check(ET.parse(xml))
        except ValueError as error:
            raise SystemExit(str(error)) from error
