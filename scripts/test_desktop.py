import unittest

from desktop import (
    COLORS,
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


class Screen:
    size = (200, 120)

    def __init__(self, right):
        self.right = right

    def getpixel(self, xy):
        return COLORS["coral" if xy[0] < 100 else self.right]


class DesktopTests(unittest.TestCase):
    def test_terminal_moves_when_a_window_is_restored(self):
        class Dock:
            size = (2048, 1536)

            def __init__(self):
                self.pixels = {}

            def getpixel(self, xy):
                return self.pixels.get(xy, (0, 0, 0))

        dock = Dock()
        self.assertIsNone(terminal_icon(dock))
        for x in (1730, 1664):
            dock.pixels = {(x - 13, 1460): (245, 245, 245)}
            self.assertEqual(terminal_icon(dock), x)
            dock.pixels[x, 1486] = (80, 80, 80)
            self.assertIsNone(terminal_icon(dock))

    def test_guest_power_checks_supply_and_policy(self):
        ac = {"source": "ac", "lowPowerMode": False}
        status = {"request": {"powerPolicy": "battery"}, "power": ac}
        log = "Now drawing from 'AC Power'"
        check_guest_power(status, "battery", log)
        for change in (
            {"power": None},
            {"power": ac | {"source": "battery"}},
            {"power": ac | {"lowPowerMode": True}},
            {"power": ac | {"batteryPercent": 0}},
            {"request": {"powerPolicy": "low"}},
        ):
            with self.assertRaises(ValueError):
                check_guest_power(status | change, "battery", log)
        with self.assertRaises(ValueError):
            check_guest_power(status, "battery", "Now drawing from 'Battery Power'")

    def test_automatic_pause_requires_coverage_and_a_frozen_renderer(self):
        request = {"id": "a", "coverageThreshold": 90}
        held = {
            "request": request,
            "pid": 101,
            "contexts": 1,
            "pausedReasons": ["coverage"],
            "minimumCoverage": 90,
            "playback": {"frames": 12, "rate": 0},
        }
        self.assertTrue(matches_pause(held, request, {"coverage"}))
        for change in (
            {"pausedReasons": ["user"]},
            {"minimumCoverage": 89.99},
            {"playback": {"rate": 1, "frames": 12}},
            {"playback": {"rate": 0, "frames": 0}},
            {"playback": {"rate": 0, "frames": 10, "error": "read failure"}},
            {"contexts": 0},
        ):
            self.assertFalse(matches_pause(held | change, request, {"coverage"}))

    def test_movie_must_cycle_without_blank_frames(self):
        night = [(60, 39, 121)] * 9
        day = [(178, 167, 180)] * 9
        check_motion([day, night, day])
        for samples in (
            [night, night],
            [night, day, night],
            [night, day],
            [day, night],
            [day, night, [(0, 0, 0)] * 9, day],
        ):
            with self.assertRaises(ValueError):
                check_motion(samples)

    def test_xpc_faults_fail_even_if_the_desktop_changes(self):
        log = (
            "END - Exporting wallpaper '<ChoiceDescriptor provider=com.zillydev.kabe.wallpaper, "
            "Providing movie thumbnail, Prepared movie snapshot, Encoded snapshot, "
            "Accepted wallpaper connection, Acquired context, Applied coral, Applied indigo"
        )
        check_log(log)
        with self.assertRaisesRegex(ValueError, "rejected"):
            check_log(log + "\nERROR - [com.zillydev.kabe.wallpaper] snapshot: failure")
        with self.assertRaisesRegex(ValueError, "Exporting wallpaper"):
            check_log(log.replace("END - Exporting", "BEGIN - Exporting"))
        with self.assertRaisesRegex(ValueError, "Encoded snapshot"):
            check_log(log.replace("Encoded snapshot", ""))
        with self.assertRaisesRegex(ValueError, "wire signature"):
            check_log(log + " received an undecodable message")
        with self.assertRaisesRegex(ValueError, "Applied indigo"):
            check_log(log.removesuffix(", Applied indigo"))

    def test_picker_thumbnail_is_not_a_desktop(self):
        preview = Screen("indigo")
        self.assertIsNone(find_tile(preview))

        class MovieTile:
            size = (212, 132)

            def getpixel(self, xy):
                return {
                    (132, 48): (255, 241, 187),
                    (52, 14): (117, 135, 178),
                    (52, 48): (219, 169, 158),
                    (162, 106): (57, 51, 72),
                }.get(xy, (0, 0, 0))

        self.assertEqual(find_tile(MovieTile()), (132, 48))
        for color in COLORS:
            self.assertFalse(all(matches(p, color) for p in desktop_samples(preview)))
        desktop = Screen("coral")
        self.assertIsNone(find_tile(desktop))
        self.assertTrue(all(matches(p, "coral") for p in desktop_samples(desktop)))

    def test_live_context_and_current_request_required(self):
        request = {"id": "a", "color": "coral"}
        live = {"pid": 123, "contexts": 1, "request": request}
        self.assertTrue(acknowledged("coral", request, live))
        for change in ({"contexts": 0}, {"pid": 0}, {"request": {**request, "id": "old"}}):
            self.assertFalse(acknowledged("coral", request, {**live, **change}))
        self.assertFalse(acknowledged("indigo", request, live))
        self.assertFalse(acknowledged("coral", request, {}))
