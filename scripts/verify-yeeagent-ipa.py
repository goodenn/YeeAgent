"""Check package contents; this does not substitute for a real device installation."""
import json
import os
from pathlib import Path
import plistlib
import struct
import sys
import zipfile
from pathlib import PurePosixPath

with zipfile.ZipFile(sys.argv[1]) as z:
    if z.testzip():
        raise SystemExit("Corrupt ZIP entry")
    names = z.namelist()
    apps = {"/".join(n.split("/")[:2]) for n in names
            if len(n.split("/")) >= 3 and n.startswith("Payload/") and n.split("/")[1].endswith(".app")}
    assert len(apps) == 1, f"Expected a single app, got {apps}"
    app = apps.pop()
    info = plistlib.loads(z.read(f"{app}/Info.plist"))
    assert info["CFBundleIdentifier"] == "com.yeenexus.yeeagent"
    assert info["CFBundleDisplayName"] == "YeeAgent"
    config = Path(__file__).resolve().parents[1] / "src-tauri" / "tauri.ios.conf.json"
    assert info["CFBundleShortVersionString"] == json.loads(config.read_text(encoding="utf-8"))["version"]
    if os.getenv("GITHUB_SHA"):
        assert info["YeeAgentCommit"] == os.environ["GITHUB_SHA"]
        assert info["CFBundleVersion"] == os.environ["GITHUB_RUN_NUMBER"]
    assert set(info["UIDeviceFamily"]) == {1, 2}, "Expected both iPhone and iPad"
    print("Verified", info["CFBundleShortVersionString"], "iPhone + iPad")
    minimum = tuple(map(int, info["MinimumOSVersion"].split(".")))
    assert (minimum + (0, 0, 0))[:3] == (17, 0, 0), "Expected iOS 17.0 deployment target"
    name = info["CFBundleExecutable"]
    assert name == PurePosixPath(name).name
    executable = z.read(f"{app}/{name}")
    # Thin, little-endian Mach-O 64-bit executable for ARM64.
    magic, cpu, _, filetype, ncmds, sizeofcmds, _, _ = struct.unpack_from("<8I", executable)
    assert (magic, cpu, filetype) == (0xfeedfacf, 0x0100000c, 2), "Not an ARM64 device executable"
    end = 32 + sizeofcmds
    assert end <= len(executable), "Invalid Mach-O load-command area"
    cursor = 32
    deployment = []
    for _ in range(ncmds):
        assert cursor + 8 <= end, "Truncated Mach-O load command"
        cmd, size = struct.unpack_from("<II", executable, cursor)
        assert size >= 8 and cursor + size <= end, "Invalid Mach-O load command size"
        if cmd == 0x32:  # LC_BUILD_VERSION
            assert size >= 24
            platform, minos = struct.unpack_from("<II", executable, cursor + 8)
            assert platform == 2, "Not a physical iOS device build"
            deployment.append(minos)
        elif cmd == 0x25:  # LC_VERSION_MIN_IPHONEOS
            assert size >= 16
            deployment.append(struct.unpack_from("<I", executable, cursor + 8)[0])
        cursor += size
    assert cursor == end
    assert deployment and all(v <= 0x00110000 for v in deployment), "Mach-O requires a newer iOS release"
    assert not any(n.startswith(f"{app}/_CodeSignature/") for n in names)
    assert any(n.startswith(f"{app}/AppIcon60x60") for n in names)
    assert info.get("CFBundleIcons"), "Missing icon declaration"
    print(f"PASS: {info['CFBundleDisplayName']} / {info['CFBundleIdentifier']} / iOS {info['MinimumOSVersion']} / ARM64")
