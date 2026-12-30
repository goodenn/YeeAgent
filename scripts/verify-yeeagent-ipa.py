"""Check package contents; this does not substitute for a real device installation."""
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
    assert tuple(map(int, info["MinimumOSVersion"].split("."))) >= (17, 0)
    name = info["CFBundleExecutable"]
    assert name == PurePosixPath(name).name
    header = z.read(f"{app}/{name}")[:8]
    # Thin, little-endian Mach-O 64-bit executable for ARM64.
    assert struct.unpack("<II", header) == (0xfeedfacf, 0x0100000c), "Not an ARM64 device binary"
    assert not any(n.startswith(f"{app}/_CodeSignature/") for n in names)
    assert any(n.startswith(f"{app}/AppIcon60x60") for n in names)
    assert info.get("CFBundleIcons"), "Missing icon declaration"
    print(f"PASS: {info['CFBundleDisplayName']} / {info['CFBundleIdentifier']} / iOS {info['MinimumOSVersion']} / ARM64")
