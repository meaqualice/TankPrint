#!/usr/bin/env python3
"""Inspect a real, local, *unsigned* iPad engineering archive; never export or upload."""
import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = Path("Products/Applications/TankPrint.app")
DWARF = Path("dSYMs/TankPrint.app.dSYM/Contents/Resources/DWARF/TankPrint")
IDENTITY = "local.tankprint.ipad"
REASONS = {"NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
           "NSPrivacyAccessedAPICategoryDiskSpace": ["E174.1"]}
PRIVACY_KEYS = {"title"} | {s + "." + k for s in ("documents", "saved", "sharing", "controls")
                            for k in ("title", "body")}


class Invalid(Exception):
    pass


def require(ok, label):
    if not ok:
        raise Invalid(label)


def run(label, *cmd):
    result = subprocess.run([str(x) for x in cmd], capture_output=True, check=False)
    require(result.returncode == 0, label)
    return result.stdout


def plist(path, label):
    require(path.is_file(), label)
    try:
        # Archived localization files can be either binary plists or OpenStep strings.
        return plistlib.loads(run(label, "/usr/bin/plutil", "-convert", "xml1", "-o", "-", path))
    except (ValueError, plistlib.InvalidFileException):
        raise Invalid(label)


def binary_uuid(path, label):
    text = run(label, "xcrun", "dwarfdump", "--uuid", path).decode()
    matches = re.findall(r"^UUID: ([0-9A-Fa-f-]{36}) \(([^)]+)\)", text, re.M)
    require(len(matches) == 1 and matches[0][1] == "arm64", label)
    return matches[0][0].upper()


def verify(archive):
    require(archive.is_dir() and archive.suffix == ".xcarchive", "archive layout")
    # This target has no framework symlinks. Reject unexpected links instead of
    # following a path outside the archive during verification or fixture copying.
    require(not any(p.is_symlink() for p in archive.rglob("*")), "unexpected archive symlink")
    app = archive / APP
    exe = app / "TankPrint"
    source = plist(ROOT / "Info.plist", "expected release metadata")
    version, build = (source[k] for k in ("CFBundleShortVersionString", "CFBundleVersion"))
    meta = plist(archive / "Info.plist", "archive metadata")
    p = meta.get("ApplicationProperties", {})
    require(meta.get("SchemeName") == "TankPrintiPad" and p.get("ApplicationPath") ==
            "Applications/TankPrint.app", "archive layout")
    require(not p.get("SigningIdentity") and not p.get("Team") and
            not (app / "embedded.mobileprovision").exists(), "unsigned engineering archive")
    # Recent linkers may emit an ad hoc signature without a signing identity.
    # Never silently accept a provisioned/distribution-signed binary as unsigned.
    sig = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", str(app)],
                         capture_output=True, env={**os.environ, "LC_ALL": "C"})
    if sig.returncode == 0:
        require(b"Authority=" not in sig.stderr and b"Signature=adhoc" in sig.stderr,
                "unsigned engineering archive")
    else:
        require(b"not signed at all" in sig.stderr, "unsigned engineering archive")
    info = plist(app / "Info.plist", "app metadata")
    for record in (info, p):
        require((record.get("CFBundleShortVersionString"), record.get("CFBundleVersion"),
                 record.get("CFBundleIdentifier")) == (version, build, IDENTITY), "version / bundle identity")
    require(info.get("CFBundleExecutable") == "TankPrint" and info.get("CFBundlePackageType") == "APPL"
            and info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"] and
            info.get("DTPlatformName") == "iphoneos" and info.get("UIDeviceFamily") == [2] and
            info.get("MinimumOSVersion") == "17.0" and p.get("Architectures") == ["arm64"], "device platform")
    platform = run("Mach-O device platform", "xcrun", "vtool", "-show-build", exe)
    require(re.search(rb"(?m)^\s*platform IOS\s*$", platform) and
            re.search(rb"(?m)^\s*minos 17\.0\s*$", platform), "Mach-O device platform")
    require(run("Mach-O architecture", "xcrun", "lipo", "-archs", exe).split() == [b"arm64"], "Mach-O architecture")
    uid = binary_uuid(exe, "executable UUID")
    require(binary_uuid(archive / DWARF, "dSYM UUID") == uid, "dSYM UUID")

    icon = info.get("CFBundleIcons~ipad", {}).get("CFBundlePrimaryIcon", {})
    require(icon.get("CFBundleIconName") == "AppIcon" and
            "AppIcon76x76" in icon.get("CFBundleIconFiles", []), "app icon registration")
    car = app / "Assets.car"
    require(car.is_file(), "compiled icon catalog")
    rendition_info = json.loads(run("compiled icon catalog", "xcrun", "assetutil", "--info", car))
    require(any(item.get("Name") == "AppIcon" and item.get("Idiom") in ("pad", "universal") and
                item.get("PixelWidth") == 1024 and item.get("PixelHeight") == 1024 and
                item.get("Opaque") is True and item.get("SizeOnDisk", 0) > 0
                for item in rendition_info), "1024px opaque compiled icon")
    png = app / "AppIcon76x76@2x~ipad.png"
    require(png.is_file(), "iPad Home Screen icon")
    props = run("iPad Home Screen icon", "/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight",
                "-g", "hasAlpha", png).decode()
    require(all(x in props for x in ("pixelWidth: 152", "pixelHeight: 152", "hasAlpha: no")), "iPad Home Screen icon")

    manifest = plist(app / "PrivacyInfo.xcprivacy", "privacy manifest")
    require(manifest.get("NSPrivacyTracking") is False and manifest.get("NSPrivacyTrackingDomains") == []
            and manifest.get("NSPrivacyCollectedDataTypes") == [], "tracking / collection declaration")
    accesses = manifest.get("NSPrivacyAccessedAPITypes", [])
    require(isinstance(accesses, list) and len(accesses) == len(REASONS)
            and all(isinstance(r, dict) for r in accesses) and
            {r.get("NSPrivacyAccessedAPIType"): r.get("NSPrivacyAccessedAPITypeReasons")
             for r in accesses} == REASONS, "required reason declarations")
    require(info.get("ITSAppUsesNonExemptEncryption") is False and "ITSEncryptionExportComplianceCode"
            not in info, "export configuration")
    dependencies = [l.strip().split(b" (", 1)[0] for l in
                    run("linked frameworks", "xcrun", "otool", "-L", exe).splitlines()[1:]]
    require(dependencies and all(d.startswith((b"/System/Library/", b"/usr/lib/")) for d in dependencies)
            and not list((app / "Frameworks").glob("*")) and not list((app / "PlugIns").glob("*")),
            "new dependency: privacy / export review needed")
    require(set(info.get("NSBonjourServices", [])) == {"_ipp._tcp", "_ipps._tcp"} and
            bool(info.get("NSLocalNetworkUsageDescription")), "local network declaration")
    language_data = {}
    for lang in ("en", "zh-Hans"):
        folder = app / (lang + ".lproj")
        prompt = plist(folder / "InfoPlist.strings", "network purpose in " + lang).get("NSLocalNetworkUsageDescription")
        notice = plist(folder / "PrivacyNotice.strings", "privacy notice in " + lang)
        require(isinstance(prompt, str) and prompt.strip() and "AirPrint" in prompt, "network purpose in " + lang)
        require(set(notice) == PRIVACY_KEYS and all(isinstance(v, str) and v.strip()
                for v in notice.values()), "privacy notice in " + lang)
        language_data[lang] = (prompt, notice)
    a, b = language_data["en"], language_data["zh-Hans"]
    require(a[0] != b[0] and all(a[1][k] != b[1][k] for k in PRIVACY_KEYS), "two distinct languages")
    return version, build, uid


def change_plist(path, fn):
    data = plist(path, "negative fixture")
    fn(data)
    path.write_bytes(plistlib.dumps(data))


def negative_tests(archive, expected_uuid):
    # Mutate only disposable copies of the successful archive, never the candidate.
    def bad_dsym(tmp):
        path = tmp / DWARF
        data, needle = path.read_bytes(), uuid.UUID(expected_uuid).bytes
        require(needle in data, "negative dSYM fixture")
        path.write_bytes(data.replace(needle, uuid.UUID(int=0).bytes, 1))

    cases = [
        ("device platform", lambda t: change_plist(t / APP / "Info.plist",
                                                   lambda p: p.update(DTPlatformName="iphonesimulator"))),
        ("dSYM UUID", bad_dsym),
        ("compiled icon catalog", lambda t: (t / APP / "Assets.car").unlink()),
        ("iPad Home Screen icon", lambda t: (t / APP / "AppIcon76x76@2x~ipad.png").unlink()),
        ("required reason declarations", lambda t: change_plist(t / APP / "PrivacyInfo.xcprivacy",
            lambda p: p.update(NSPrivacyAccessedAPITypes=[r for r in p["NSPrivacyAccessedAPITypes"]
                      if r["NSPrivacyAccessedAPIType"] != "NSPrivacyAccessedAPICategoryDiskSpace"]))),
        ("export configuration", lambda t: change_plist(t / APP / "Info.plist",
                                                       lambda p: p.update(ITSAppUsesNonExemptEncryption="NO"))),
        ("privacy notice in zh-Hans", lambda t: (t / APP / "zh-Hans.lproj/PrivacyNotice.strings").unlink())]
    for expected, mutate in cases:
        with tempfile.TemporaryDirectory(prefix="tankprint-ipad-check-") as scratch:
            # verify() rejected symlinks; do not hard-link the disposable copies.
            tmp = Path(scratch) / "Copy.xcarchive"
            shutil.copytree(archive, tmp, symlinks=True)
            mutate(tmp)
            try:
                verify(tmp)
            except Invalid as error:
                require(str(error) == expected, "wrong rejection: " + str(error))
            else:
                raise Invalid("accepted broken archive: " + expected)
        print("PASS rejected:", expected)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("archive", type=Path)
    p.add_argument("--negative-tests", action="store_true")
    a = p.parse_args()
    archive = a.archive.resolve()
    version, build, uid = verify(archive)
    print(f"PASS iPad {version} ({build}), arm64 iOS 17.0, dSYM {uid}, opaque compiled icons, "
          "EN/ZH notices, privacy manifest and export flag; no distribution signature", flush=True)
    if a.negative_tests:
        negative_tests(archive, uid)


if __name__ == "__main__":
    try:
        main()
    except (Invalid, OSError, ValueError) as error:
        sys.exit("FAIL: " + str(error))
