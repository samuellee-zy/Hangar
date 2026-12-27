"""Verify the contents of a staged Mac app before publishing it to the build directory."""
import json
import plistlib
from pathlib import Path
import subprocess
import sys


def require(condition, message):
    if not condition:
        raise SystemExit("Invalid Hangar bundle. " + message)


def check_privacy(info):
    # macOS terminates the host before it can present a permission prompt if
    # Chromium requests a protected resource without a purpose string.
    for key in ("NSBluetoothAlwaysUsageDescription", "NSCameraUsageDescription",
                "NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription"):
        value = info.get(key)
        require(isinstance(value, str) and value.strip(), f"Missing privacy explanation for {key}")


def check(app, mode):
    require(mode in {"--fixture", "--candidate", "--release", "--distribution"}, "Unknown packaging mode")
    contents = app / "Contents"
    frameworks = contents / "Frameworks"
    resources = contents / "Resources"
    binary = contents / "MacOS" / "Hangar"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    check_privacy(info)
    fixture = mode == "--fixture"
    identifier = "dev.hangar.mac.fixture" if fixture else "dev.hangar.mac"
    require(info["CFBundleIdentifier"] == identifier and info["CFBundleExecutable"] == binary.name,
            "Unexpected identifier or executable")
    require({item.name for item in binary.parent.iterdir()} == {binary.name} and not binary.is_symlink(),
            "Unexpected launcher in Contents/MacOS")
    schemes = [scheme for group in info.get("CFBundleURLTypes", []) for scheme in group["CFBundleURLSchemes"]]
    expected_schemes = ["hangar", "mailto"] if mode in {"--release", "--distribution"} else []
    require(sorted(schemes) == expected_schemes, "Incorrect URL handlers for this build")
    require(info.get("CFBundleIconFile") == "Hangar.icns"
            and (resources / "Hangar.icns").read_bytes()[:4] == b"icns", "Missing Mac icon")
    require(subprocess.check_output(["lipo", "-archs", binary], text=True).strip() == "arm64",
            "Expected an Apple Silicon executable")
    require("/AVKit.framework/" in subprocess.check_output(["otool", "-L", binary], text=True),
            "The in-window video player requires AVKit")
    helpers = {f"Hangar Helper{suffix}.app" for suffix in ("", " (Alerts)", " (GPU)", " (Plugin)", " (Renderer)")}
    required = helpers | {"Chromium Embedded Framework.framework", "Hangar WhatsApp Helper"}
    require({item.name for item in frameworks.iterdir()} == required, "Unexpected embedded frameworks or helpers")
    require((resources / "public-page.js").exists() == fixture, "Incorrect browser fixture resources")
    if not fixture:
        executable = binary.read_bytes()
        require(not any(item in executable for item in (
            b"use-mock-keychain", b"HANGAR_BACKGROUND_FIXTURE", b"HANGAR_X_VIDEO_FIXTURE",
            b"HANGAR_WORKSPACE_FIXTURE", b"HANGAR_PUBLIC_CHECK", b"HANGAR_WORKSPACE_TLS",
            b"HANGAR_SIGNIN_WINDOW_TEST", b"fictional-organization.okta.com", b"ip-address-space-overrides")),
                "Test switches in a daily build")
    for item in resources.rglob("*"):
        name = item.name.casefold()
        require(name != "node_modules" and not name.endswith((".asar", ".asar.unpacked", ".node")),
                "Unexpected desktop runtime resources")
    for name in ("icons/NOTICE", "CEF-LICENSE.txt", "CEF-CREDITS.html", "Hangar-LICENSE.txt",
                 "filters.js", "blocking.txt", "push-subscription.js", "push-wire.js", "playback.js",
                 "page-tools.js", "registrations.json"):
        require((resources / name).stat().st_size > 0, f"Empty {name}")
    entries = json.loads((resources / "catalog.json").read_bytes())
    rules = json.loads((resources / "page-rules.json").read_bytes())
    require(entries and len(entries) == len(rules) and {row["id"] for row in entries} == rules.keys(),
            "Catalog and browser rules do not match")
    for row in entries:
        if row.get("icon"):
            require((resources / "icons" / (row["icon"] + ".svg")).is_file(), f"Missing icon for {row['id']}")
    print(f"Verified arm64 host, browser helpers, icon, licenses and {len(entries)} catalog entries ({mode}).")


if __name__ == "__main__":
    check(Path(sys.argv[1]), sys.argv[2])
