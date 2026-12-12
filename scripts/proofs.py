"""Select the wallpaper in a disposable Tart guest. Only VNC receives input."""

import json
import os
import pty
import re
import select
import shutil
import subprocess
import tempfile
import time
import uuid
from contextlib import contextmanager, suppress
from pathlib import Path
from urllib.parse import unquote, urlsplit

from desktop import (
    acknowledged,
    check_guest_power,
    check_log,
    check_motion,
    desktop_samples,
    find_tile,
    matches,
    matches_pause,
    terminal_icon,
)
from PIL import Image
from vncdotool import api
from vncdotool import client as vnc

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build/Kabe.noindex"
IMAGE = "ghcr.io/cirruslabs/macos-golden-gate-vanilla@sha256:c99bbb255b57ad469cdef23f424a0579dd7881d8c57395a90dca5166b4c5c2ed"


def wait(description, check, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = check()
        if result:
            return result
        time.sleep(0.5)
    raise TimeoutError(
        f"Timed out waiting for {description}. Inspect the saved guest screen and log."
    )


class GuestScreen(vnc.VNCDoToolClient):
    def updateDesktopSize(self, width, height):
        super().updateDesktopSize(width, height)
        # vncdotool resizes the canvas but keeps requesting the boot framebuffer's bounds.
        self.width, self.height = width, height


class GuestFactory(vnc.VNCDoToolFactory):
    protocol = GuestScreen


def connect(fd, process):
    # Tart prints the ephemeral URL on a terminal. Keep it out of the proof log.
    output = bytearray()

    def address():
        if process.poll() is not None:
            raise RuntimeError("Tart exited during startup")
        if select.select([fd], [], [], 1)[0]:
            output.extend(os.read(fd, 4096))
            return re.search(rb"vnc://[^\s]+(?=\s)", output)

    url = urlsplit(wait("Tart VNC", address, 90)[0].decode())
    if url.hostname not in {"localhost", "127.0.0.1"} or not url.port:
        raise RuntimeError("Expected a local Tart VNC endpoint")
    # Wait for the guest to switch from its boot framebuffer to the desktop.
    time.sleep(80)
    return api.connect(
        f"127.0.0.1::{url.port}",
        password=unquote(url.password or ""),
        factory_class=GuestFactory,
        timeout=105,
    )


@contextmanager
def guest():
    name = f"kabe-proof-{uuid.uuid4().hex[:12]}"
    env = {**os.environ, "TART_NO_AUTO_PRUNE": "1"}
    subprocess.run(["tart", "clone", IMAGE, name], check=True, env=env)
    try:
        yield name, env
    finally:
        api.shutdown()
        subprocess.run(["tart", "delete", name], check=True)


@contextmanager
def boot(name, env, share, output):
    process = None
    master, slave = pty.openpty()
    try:
        process = subprocess.Popen(
            [
                "tart",
                "run",
                name,
                "--no-graphics",
                "--no-audio",
                "--no-clipboard",
                "--no-usb-accessories",
                "--vnc-experimental",
                f"--dir=kabe:{share}",
            ],
            stdout=slave,
            stderr=slave,
            env=env,
        )
        with connect(master, process) as client:
            try:
                yield client
            except Exception:
                (share / "finish").touch()
                with suppress(Exception):
                    capture(client, output / "failure.png")
                raise
    finally:
        os.close(slave)
        if process and process.poll() is None:
            subprocess.run(["tart", "stop", name], timeout=45, check=True)
            process.wait(timeout=30)
        os.close(master)
        for log in [*share.glob("*.log"), *share.glob("*.json")]:
            shutil.copyfile(log, output / log.name)


def type_text(client, text):
    for char in text:
        client.keyPress({" ": "space", "*": "shift-8", "V": "shift-v"}.get(char, char))
        time.sleep(0.06)
    client.keyPress("return")


def capture(client, path):
    client.captureScreen(str(path))
    with Image.open(path) as image:
        return image.convert("RGB")


def click(client, x, y):
    client.mouseMove(x, y)
    client.mousePress(1)


def launch_script(client, icon_x):
    click(client, icon_x, 1470)
    time.sleep(4)
    type_text(client, "bash /Volumes/*/kabe/start")


def completed(share):
    path = share / "exit-code"
    if path.exists() and (code := path.read_text().strip()):
        if code != "0":
            raise RuntimeError(f"Guest exited with {code}. Inspect guest.log.")
        return True
    return False


def start(client, share, output):
    # This image restores a Finder window and has Terminal pinned in the Dock.
    def ready():
        client.mouseMove(400, 400)
        screen = capture(client, output / "boot.png")
        if screen.size == (2048, 1536) and min(screen.getpixel((1024, 768))) > 225:
            return terminal_icon(screen)
        return None

    icon = wait("Finder on the pinned guest desktop", ready, 105)
    click(client, 155, 232)
    time.sleep(1)
    launch_script(client, icon)
    wait("guest registration", lambda: (share / "poster.request").exists() or completed(share))
    click(client, 154, 134)
    time.sleep(1)
    (share / "open-settings").touch()
    time.sleep(5)
    for _ in range(14):
        screen = capture(client, output / "picker.png")
        tile = find_tile(screen)
        if tile:
            shutil.copyfile(share / "poster.png", output / "poster.png")
            click(client, *tile)
            request = read_json(share / "poster.request")

            def selected(request=request):
                status = read_json(share / "status.json")
                return (
                    status
                    and acknowledged(None, request, status)
                    and status.get("playback", {}).get("frames")
                )

            wait("movie tile activation", selected)
            click(client, 336, 166)
            time.sleep(1)
            (share / "poster.seen").touch()
            return
        client.mouseMove(screen.width * 3 // 5, screen.height // 2)
        for _ in range(10):
            client.mousePress(4)
            time.sleep(0.1)
        time.sleep(1)
    raise RuntimeError("Kabe thumbnail missing from guest Wallpaper settings")


def check_color(client, share, output, color):
    request = wait(color, lambda: read_json(share / f"{color}.request"))

    def live():
        status = read_json(share / "status.json")
        if status and acknowledged(color, request, status):
            return status

    status = wait(f"live {color} acknowledgment", live)

    def desktop():
        screen = capture(client, output / f"{color}.png")
        pixels = desktop_samples(screen)
        if all(matches(pixel, color) for pixel in pixels):
            return pixels

    pixels = wait(f"{color} desktop pixels", desktop, 15)
    result = f"{color} {status}, sampled RGB {pixels}"
    print(result, flush=True)
    with (output / "samples.log").open("a") as log:
        print(result, file=log)
    (share / f"{color}.seen").touch()


def check_movie(client, share, output):
    log = output / "samples.log"

    def command(step):
        request = wait(step, lambda: read_json(share / f"{step}.request"))
        if not request.get("video") or request["paused"] != (step == "pause"):
            raise ValueError(f"Unexpected {step} request")

        def current():
            status = read_json(share / "status.json")
            if not status or not acknowledged(None, request, status):
                return None
            state = status.get("playback", {})
            if state.get("error"):
                raise RuntimeError(state["error"])
            if state.get("frames") and state.get("rate") == int(step != "pause"):
                return status

        return wait(f"live {step}", current)

    def frame(name):
        pixels = desktop_samples(capture(client, output / f"{name}.png"))
        state = read_json(share / "status.json")["playback"]
        with log.open("a") as file:
            print(name, state, pixels, file=file)
        return pixels

    playing = command("play")
    time.sleep(0.25)
    samples = []
    for i in range(32):
        samples.append(frame(f"movie-{i:02d}"))
        state = read_json(share / "status.json")["playback"]
        # Sample through the second daylight peak before testing suspension.
        if state["loops"] >= 1 and state["seconds"] >= 4.5:
            break
        time.sleep(0.12)
    if state["loops"] < 1 or state["frames"] <= 72:
        raise ValueError("Expected a second pass through the 72-frame movie")
    lead = state.get("minimumLoopLeadSeconds")
    if not lead or lead <= 0:
        raise ValueError(f"First frame missed the loop boundary. Queue lead was {lead} seconds")
    check_motion(samples)
    (share / "play.seen").touch()
    paused = command("pause")
    time.sleep(0.25)
    still = frame("paused")
    time.sleep(1.1)
    # A still desktop may have no new VNC framebuffer until the menu clock changes.
    client.mouseMove(102, 1470)
    if frame("held") != still or read_json(share / "status.json") != paused:
        raise ValueError("The desktop, playback clock and decoder must hold during pause")
    client.mouseMove(400, 400)
    (share / "pause.seen").touch()
    resumed = command("resume")
    if any(status["pid"] != playing["pid"] for status in (paused, resumed)):
        raise ValueError("Playback restarted in a different process")
    if resumed["playback"]["seconds"] < paused["playback"]["seconds"]:
        raise ValueError("Resume reset the playhead")

    def moving():
        current = frame("resumed")
        state = read_json(share / "status.json")["playback"]
        return (
            state["frames"] > paused["playback"]["frames"] and abs(current[2][1] - still[2][1]) > 25
        )

    wait("moving desktop after resume", moving, 8)
    print(f"Playback verified over {len(samples)} desktop frames, including loop, pause and resume")
    (share / "resume.seen").touch()


def check_automatic(client, share, output):
    log = output / "samples.log"
    previous = read_json(share / "status.json")
    power_log = (share / "power.log").read_text()
    check_guest_power(previous, "low", power_log)
    for step, reasons in [
        ("battery", set()),
        ("off", set()),
        ("low", set()),
        ("cover", {"coverage"}),
        ("manual", {"coverage", "user"}),
        ("expose", {"user"}),
        ("restart", set()),
        ("cover2", {"coverage"}),
        ("uncover", set()),
    ]:
        request = wait(step, lambda step=step: read_json(share / f"{step}.request"))

        def transition(request=request, reasons=reasons):
            status = read_json(share / "status.json")
            if status and matches_pause(status, request, reasons):
                return status

        current = wait(step + " playback", transition)
        if current["pid"] != previous["pid"] or request["video"] != previous["request"]["video"]:
            raise ValueError("Keep the same movie and extension across visibility changes")
        if step in {"battery", "off", "low"}:
            check_guest_power(current, step, power_log)
            if current["playback"]["seconds"] < previous["playback"]["seconds"]:
                raise ValueError("Changing power rules must preserve the playback position")
        with log.open("a") as file:
            print(step, current, file=file)
        print(step, current["pausedReasons"], current["minimumCoverage"], flush=True)
        # Adding a manual pause under the same window does not repaint the guest.
        if step != "manual":
            pixels = desktop_samples(capture(client, output / f"{step}.png"))
        time.sleep(1.2)
        later = read_json(share / "status.json")
        if not matches_pause(later, request, reasons):
            raise ValueError(f"Unstable pause state during {step}")
        if reasons:
            if later["playback"] != current["playback"]:
                raise ValueError(f"Clock or decoder advanced during {step}")
            if "user" in reasons and previous["playback"] != current["playback"]:
                raise ValueError("Changing overlapping pause reasons must keep the same frame")
        else:
            after = desktop_samples(capture(client, output / f"{step}-moving.png"))
            if later["playback"]["frames"] <= current["playback"]["frames"] or after == pixels:
                raise ValueError(f"Expected renewed desktop motion after {step}")
        previous = current
        (share / f"{step}.seen").touch()

    for step, suspended in [
        ("lock", {"locked"}),
        ("sleep", {"locked", "displaySleep"}),
        ("wake", {"locked"}),
    ]:
        request = wait(step, lambda step=step: read_json(share / f"{step}.request"))
        if not request.get("paused") or request["video"] != previous["request"]["video"]:
            raise ValueError("Keep a manual desktop pause throughout the lock test")
        if step == "lock":
            wait(
                "manual desktop pause",
                lambda request=request: matches_pause(
                    read_json(share / "status.json"), request, {"user"}
                ),
            )
            click(client, 50, 30)
            time.sleep(0.6)
            for key in "lock":
                client.keyPress(key)
                time.sleep(0.08)
            capture(client, output / "apple-menu.png")
            client.keyPress("return")
        if step == "wake":
            client.keyPress("shift")

        def observed(suspended=suspended, request=request):
            observation = read_json(share / "desktop.json")
            status = read_json(share / "status.json")
            if not observation or set(observation["suspended"]) != suspended:
                return None
            if status.get("lockScreenActive") and matches_pause(
                status, request, suspended - {"locked"}
            ):
                return observation, status

        observation, status = wait(step + " lock playback state", observed, 20)
        time.sleep(1)
        if step == "sleep":
            if status["playback"] != read_json(share / "status.json")["playback"]:
                raise ValueError("Display sleep must hold the lock wallpaper")
        else:
            sky = []
            for index in range(16):
                path = output / f"{step}-{index:02}.png"
                sky.append(desktop_samples(capture(client, path))[2][1])
                if max(sky) - min(sky) > 60:
                    break
                time.sleep(0.16)
            later = observed()
            with log.open("a") as file:
                print(step, "sky", sky, file=file)
            if not later or later[1]["playback"]["frames"] <= status["playback"]["frames"]:
                raise ValueError("Expected advancing video frames while locked")
            if max(sky) - min(sky) <= 60:
                raise ValueError(f"Lock Screen stayed still during {step}: {sky}")
        with log.open("a") as file:
            print(step, observation, status, file=file)
        print(step, observation, flush=True)
        (share / f"{step}.seen").touch()


def read_json(path):
    return json.loads(path.read_text()) if path.is_file() else None


def run(share, output):
    shutil.copyfile(ROOT / "build/Kabe.zip", share / "Kabe.zip")
    shutil.copyfile(ROOT / "scripts/install.sh", share / "install")
    shutil.copyfile(ROOT / "build/guest-cover", share / "guest-cover")
    shutil.copyfile(ROOT / "scripts/guest.sh", share / "start")
    shutil.copyfile(ROOT / "build/loop.mp4", share / "loop.mp4")
    with guest() as (name, env):
        with boot(name, env, share, output) as client:
            start(client, share, output)
            check_color(client, share, output, "coral")
            check_color(client, share, output, "indigo")
            check_movie(client, share, output)
            check_automatic(client, share, output)
            wait("guest logs", lambda: completed(share))
            time.sleep(1)
            check_log((share / "extension.log").read_text())
        print("Booting the same guest to check launch at login", flush=True)
        (share / "exit-code").unlink()
        with boot(name, env, share, output) as client:

            def signed_in():
                client.mouseMove(400, 400)
                screen = capture(client, output / "login.png")
                return terminal_icon(screen)

            icon = wait("Terminal in the Dock after sign-in", signed_in, 90)
            launch_script(client, icon)
            wait("login verification", lambda: completed(share))
            print("Verified companion launch and login opt-out", flush=True)


if __name__ == "__main__":
    evidence = ROOT / "screenshots" / time.strftime("video-%Y%m%d-%H%M%S")
    evidence.mkdir(parents=True)
    print(f"Saving guest evidence in {evidence}", flush=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as directory:
        run(Path(directory), evidence)
