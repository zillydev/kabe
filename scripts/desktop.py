"""Acceptance checks shared by the VM driver and its negative tests."""

import time


def wait_for_boot(look, drop_capture, timeout=300, clock=time.monotonic, sleep=time.sleep):
    # Virtualization can answer no capture for a while after the boot screen. Kabe isn't installed
    # yet, so asking again hides none of its failures.
    deadline = clock() + timeout
    while clock() < deadline:
        try:
            if icon := look():
                return icon
        except TimeoutError:
            drop_capture()
        sleep(0.5)
    raise TimeoutError("Timed out waiting for Finder on the pinned guest desktop. Inspect boot.png.")


def acknowledged(request, status):
    return (
        bool(request.get("id"))
        and status.get("request") == request
        and status.get("contexts", 0) > 0
        and status.get("pid", 0) > 0
    )


def desktop_samples(screen):
    width, height = screen.size
    return [
        screen.getpixel((width * x // 10, height * y // 4)) for y in (1, 2, 3) for x in (4, 6, 8)
    ]


def terminal_icon(screen):
    if screen.size == (2048, 1536):
        # A restored minimized window shifts Terminal left in the guest Dock.
        for x in (1730, 1664):
            black = all(max(screen.getpixel((x + dx, 1486))) < 30 for dx in (-9, 0, 9))
            prompt = any(min(screen.getpixel((x + dx, 1460))) > 140 for dx in range(-20, -4))
            if black and prompt:
                return x
    return None


def find_tile(screen):
    # Match the test movie's sun, gradient sky and mountain silhouette at picker scale.
    width, height = screen.size
    for y in range(36, height - 60, 6):
        for x in range(90, width - 36, 6):
            r, g, b = screen.getpixel((x, y))
            if r < 235 or g < 220 or not 160 <= b <= 215:
                continue
            sky = screen.getpixel((x - 80, y - 34))
            horizon = screen.getpixel((x - 80, y))
            mountain = screen.getpixel((x + 30, y + 58))
            if (
                sky[2] > sky[0] + 20
                and horizon[0] > horizon[2] + 32
                and max(mountain) < 115
                and mountain[2] > mountain[0]
            ):
                return x, y
    return None


def check_log(log):
    if "received an undecodable message" in log:
        raise ValueError("Match the XPC method and reply types to WallpaperAgent's wire signature")
    if "Unexpected destination fields" in log:
        raise ValueError(
            "Unwrap WallpaperCreationRequestXPC and WallpaperUpdateRequestXPC destination fields without falling back"
        )
    if any(
        "ERROR -" in line and "snapshot" in line.lower() and "com.zillydev.kabe.wallpaper" in line
        for line in log.splitlines()
    ):
        raise ValueError("WallpaperAgent rejected a Kabe snapshot")
    for message in (
        "Providing movie thumbnail",
        "Prepared movie snapshot",
        "Encoded snapshot",
        "END - Exporting wallpaper '<ChoiceDescriptor provider=com.zillydev.kabe.wallpaper,",
        "Accepted wallpaper connection",
        "Acquired context",
        "Applied video",
    ):
        if message not in log:
            raise ValueError(f"Missing extension evidence for {message}")


def check_motion(samples):
    # The top-right sky alternates between violet and warm daylight over a three-second loop.
    green = [pixels[2][1] for pixels in samples]
    if any(max(pixels[2]) < 45 for pixels in samples):
        raise ValueError("Blank movie frame on the desktop")
    if not green or max(green) - min(green) < 65:
        raise ValueError("Expected a full change in the sky over the loop")
    # Seeing the second sunrise distinguishes a loop from a clip that stops at the last frame.
    if not any(
        g < 65 and max(green[:i]) > 130 and max(green[i + 1 :]) > 130
        for i, g in enumerate(green)
        if 0 < i < len(green) - 1
    ):
        raise ValueError("The sky must return to daylight after the first sunset")


def matches_pause(status, request, reasons):
    playback = status.get("playback") or {}
    locked = bool(status.get("lockScreenActive"))
    coverage_ok = locked or (
        ("coverage" in reasons) == (status["minimumCoverage"] >= request["coverageThreshold"])
    )
    return (
        acknowledged(request, status)
        and "minimumCoverage" in status
        and set(status.get("pausedReasons", [])) == set(reasons)
        and coverage_ok
        and playback.get("rate") == int(not reasons)
        and playback.get("frames", 0) > 0
        and not playback.get("error")
    )


def check_guest_power(status, policy, source_log):
    power = status.get("power")
    if not power or status["request"].get("powerPolicy") != policy:
        raise ValueError("Publish the current power reading and selected power rule")
    if "AC Power" not in source_log or power.get("source") != "ac":
        raise ValueError("Verify the guest's IOKit supply against pmset -g batt")
    if power.get("lowPowerMode") is not False or power.get("batteryPercent") is not None:
        raise ValueError("Expected a guest without a battery or Low Power Mode")
