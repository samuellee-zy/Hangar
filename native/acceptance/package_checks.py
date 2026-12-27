"""Keep Mac permission and test-only sign-in regressions out of daily packages."""
from contextlib import redirect_stdout
import io
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile
from unittest.mock import patch

from workspace import NATIVE, ROOT


def run():
    check = runpy.run_path(str(ROOT / "scripts/check-app.py"))["check"]
    source = NATIVE / "Contents"
    info = plistlib.loads((source / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Build the disposable fixture first")
    check(NATIVE, "--fixture")
    rejected = 0
    with tempfile.TemporaryDirectory() as directory:
        # The real fixture above covers Mach-O inspection. Use a non-executable
        # model here so each test can change just one property of the bundle.
        app = Path(directory) / "Model.app"
        contents = app / "Contents"
        frameworks = contents / "Frameworks"
        frameworks.mkdir(parents=True)
        for item in (source / "Frameworks").iterdir():
            (frameworks / item.name).touch()
        resources = contents / "Resources"
        shutil.copytree(source / "Resources", resources, ignore=shutil.ignore_patterns("public-page.js"))
        binary = contents / "MacOS/Hangar"
        binary.parent.mkdir()
        manifest = contents / "Info.plist"
        daily = dict(info, CFBundleIdentifier="dev.hangar.mac",
                     CFBundleURLTypes=[{"CFBundleURLSchemes": ["hangar", "mailto"]}])
        manifest.write_bytes(plistlib.dumps(daily))
        binary.write_bytes(b"model")

        def reject(reason, mode="--release"):
            nonlocal rejected
            try:
                check(app, mode)
            except SystemExit as error:
                if reason not in str(error):
                    raise AssertionError(f"Expected {reason}, got {error}") from error
                rejected += 1
                return
            raise AssertionError(f"Accepted invalid package ({reason})")

        def inspect(args, **kwargs):
            assert args[-1] == binary
            return {"lipo": "arm64", "otool": "/System/Library/Frameworks/AVKit.framework/Versions/A/AVKit"}[args[0]]

        # Only the real app above should appear as verified in the build log.
        with patch.object(subprocess, "check_output", inspect), redirect_stdout(io.StringIO()):
            check(app, "--release")
            check(app, "--distribution")
            reject("URL handlers", "--candidate")
            reject("identifier", "--fixture")
            reject("Unknown packaging", "--unknown")
            for key in ("NSBluetoothAlwaysUsageDescription", "NSCameraUsageDescription",
                        "NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription"):
                for value in (None, "   "):
                    changed = daily.copy()
                    if value is None:
                        del changed[key]
                    else:
                        changed[key] = value
                    manifest.write_bytes(plistlib.dumps(changed))
                    reject(key)
            # Hangar may send an approved link to Verify, never register as Verify.
            for schemes in (["mailto"], ["hangar", "mailto", "com-okta-authenticator"]):
                manifest.write_bytes(plistlib.dumps(dict(daily, CFBundleURLTypes=[{"CFBundleURLSchemes": schemes}])))
                reject("URL handlers")
            manifest.write_bytes(plistlib.dumps(daily))
            for marker in (b"use-mock-keychain", b"HANGAR_BACKGROUND_FIXTURE", b"HANGAR_X_VIDEO_FIXTURE",
                           b"HANGAR_WORKSPACE_FIXTURE", b"HANGAR_PUBLIC_CHECK", b"HANGAR_WORKSPACE_TLS",
                           b"HANGAR_SIGNIN_WINDOW_TEST", b"fictional-organization.okta.com", b"ip-address-space-overrides"):
                binary.write_bytes(b"model\0" + marker + b"\0")
                reject("Test switches")
            binary.write_bytes(b"model")
            for extra, reason in ((resources / "public-page.js", "browser fixture"),
                                  (binary.parent / "Other", "launcher"),
                                  (frameworks / "Other", "embedded frameworks"),
                                  (resources / "old.ASAR", "desktop runtime")):
                extra.touch()
                reject(reason)
                extra.unlink()
            check(app, "--release")
    print(f"Rejected {rejected} simulated packaging errors. The original fixture was unchanged.")


if __name__ == "__main__":
    run()
