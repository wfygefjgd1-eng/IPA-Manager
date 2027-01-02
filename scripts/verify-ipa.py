#!/usr/bin/env python3
"""Validate the release ZIP, the host app and both extension registrations."""

import os
import plistlib
import re
import struct
import sys
import zipfile
from pathlib import Path


def require(condition, message):
    if not condition:
        raise SystemExit(f"::error::{message}")


def check_png(data, side, require_rgb=False):
    # Xcode may place an iOS CgBI chunk before IHDR in device icons.
    header = data.find(b"IHDR", 8, 48)
    require(data.startswith(b"\x89PNG\r\n\x1a\n") and header >= 12, "Invalid PNG icon")
    width, height, depth, color = struct.unpack_from(">IIBB", data, header + 4)
    require(width == height == side, f"Expected {side}px icon, found {width}x{height}")
    if require_rgb:
        require(depth == 8 and color == 2, "Source icon must be an opaque 8-bit RGB PNG")


def check_executable(archive, path, minimum):
    """Verify the actual binary. Info.plist also exists on simulator builds."""
    require(archive.getinfo(path).external_attr >> 16 & 0o111, f"{path} is not executable")
    image = archive.read(path)
    require(len(image) >= 32, f"Truncated Mach-O in {path}")
    magic, cpu, _, kind, count, size, _, _ = struct.unpack_from("<8I", image)
    require((magic, cpu, kind) == (0xfeedfacf, 0x0100000c, 2), f"{path} is not an arm64 executable")
    offset, limit = 32, 32 + size
    require(limit <= len(image) and 0 < count <= size // 8, f"Invalid Mach-O header in {path}")
    platforms = []
    for _ in range(count):
        require(offset + 8 <= limit, f"Missing load command in {path}")
        command, length = struct.unpack_from("<2I", image, offset)
        require(length >= 8 and length % 8 == 0 and offset + length <= limit,
                f"Invalid load command in {path}")
        if command == 0x32:  # LC_BUILD_VERSION
            require(length >= 24, f"Invalid build version in {path}")
            platforms.append(struct.unpack_from("<2I", image, offset + 8))
        offset += length
    major, minor = map(int, minimum.split("."))
    require(offset == limit and platforms == [(2, major << 16 | minor << 8)],
            f"{path} requires iPhoneOS {minimum} device build")


def verify(path):
    project = Path("project.yml").read_text()
    minimum = re.search(r'iOS: "(\d+\.\d+)"', project)[1]
    version = re.search(r'MARKETING_VERSION: "([^"]+)"', project)[1]
    build = re.search(r'CURRENT_PROJECT_VERSION: "(\d+)"', project)[1]
    if os.getenv("GITHUB_REF_TYPE") == "tag":
        require(os.environ["GITHUB_REF_NAME"] == f"v{version}", "Tag and IPA version differ")
        notes = Path("RELEASE_NOTES.md").read_text(encoding="utf-8").lstrip()
        require(notes.startswith(f"## IPA GaN {version}\n") or notes.startswith(f"## IPA GaN {version}\r\n"),
                f"RELEASE_NOTES.md does not start with ## IPA GaN {version}")
    require(version.endswith(f".{build}"), "Build and marketing versions differ")

    for ent_path in ("IPAManager.entitlements",
                     "Sources/ShareExtension/IPAManagerShare.entitlements",
                     "Sources/ShareExtension/IPAManagerAction.entitlements"):
        ent_file = Path(ent_path)
        if ent_file.exists():
            groups = plistlib.loads(ent_file.read_bytes()).get("com.apple.security.application-groups", [])
            require("group.com.ipamanager.app" in groups, f"Missing shared App Group in {ent_path}")

    catalog = Path("Sources/Assets.xcassets")
    check_png((catalog / "AppIcon.appiconset/AppIcon.png").read_bytes(), 1024, require_rgb=True)
    app = "Payload/IPA GaN.app/"
    bundle = "com.ipamanager.app"
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(archive.testzip() is None, "IPA CRC failed")
        require(names and names[0] == "Payload/" and all(n == "Payload/" or n.startswith(app) for n in names),
                "Expected exactly one Payload/IPA GaN.app")
        require(len(names) == len(set(names)), "Duplicate entries in IPA")
        require(all(not set(n.removesuffix("/").split("/")) & {"", ".", ".."} and "\\" not in n
                    for n in names), "Invalid path in IPA")
        require(not any((entry.external_attr >> 16) & 0o170000 == 0o120000
                        for entry in archive.infolist()), "Unexpected symlink in IPA")
        require(not any(n.lower().rstrip("/").endswith((".p12", ".pfx", ".key", ".pem", ".mobileprovision",
                        ".mobileconfig", ".xctest", ".ipa")) or "/signingfixtures/" in n.lower() or
                        ".xctest/" in n.lower() for n in names), "Unexpected signing or test files in IPA")
        extensions = {n.split(".appex/")[0] for n in names if ".appex/" in n}
        require(extensions == {app + "PlugIns/IPA GaN " + s for s in ("Share", "Action")},
                "Unexpected extension bundle in IPA")

        def check_info(folder, name, display_name, identifier):
            info = plistlib.loads(archive.read(folder + "Info.plist"))
            for key, expected in {
                "CFBundleDisplayName": display_name, "CFBundleName": name,
                "CFBundleIdentifier": identifier, "CFBundleShortVersionString": version,
                "CFBundleVersion": build, "CFBundleSupportedPlatforms": ["iPhoneOS"],
                "CFBundleExecutable": name, "MinimumOSVersion": minimum,
                "CFBundlePackageType": "APPL" if folder == app else "XPC!",
            }.items():
                require(info.get(key) == expected, f"{folder} unexpected {key} = {info.get(key)}")
            require(1 in info["UIDeviceFamily"], f"{folder} does not support iPhone")
            check_executable(archive, folder + name, minimum)
            return info

        info = check_info(app, "IPA GaN", "IPA GaN", bundle)
        require(info["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon" and
                app + "Assets.car" in names, "App icon missing")
        check_png(archive.read(app + "AppIcon60x60@2x.png"), 120)
        require("audio" in info["UIBackgroundModes"], "Background install mode missing")
        require(bool(info.get("NSLocalNetworkUsageDescription")), "Local network usage description missing")
        ats = info.get("NSAppTransportSecurity", {})
        require(ats.get("NSAllowsArbitraryLoads") is False and ats.get("NSAllowsLocalNetworking") is True,
                "ATS local networking hardening changed")
        require(info["UIFileSharingEnabled"] and not info["LSSupportsOpeningDocumentsInPlace"] and
                not info["UISupportsDocumentBrowser"], "Document handoff changed")
        require(any("ipamanager" in item["CFBundleURLSchemes"] for item in info["CFBundleURLTypes"]),
                "Import URL scheme missing")
        types = {t for item in info["CFBundleDocumentTypes"] for t in item["LSItemContentTypes"]}
        require({"com.apple.itunes.ipa", "com.ipamanager.ipa", "public.zip-archive", "public.data"} <= types,
                "Document types missing")
        extensions = {ext for item in info["UTImportedTypeDeclarations"]
                      for ext in item["UTTypeTagSpecification"]["public.filename-extension"]}
        require({"ipa", "p12", "pfx", "mobileprovision"} <= extensions, "File registrations missing")

        for suffix, title, point in [("Share", "分享", "com.apple.share-services"),
                                     ("Action", "接收", "com.apple.ui-services")]:
            name = f"IPA GaN {suffix}"
            folder = f"{app}PlugIns/{name}.appex/"
            extension = check_info(folder, name, f"IPA GaN {title}", f"{bundle}.{suffix}")["NSExtension"]
            require(extension["NSExtensionPointIdentifier"] == point, f"{name} extension type changed")
            require(extension["NSExtensionPrincipalClass"] == name.replace(" ", "_") + ".ShareViewController",
                    f"{name} principal class changed")
            rule = extension["NSExtensionActivationRule"]
            require(rule.get("NSExtensionActivationSupportsFileWithMaxCount", 0) > 0 and
                    "NSExtensionActivationSupportsFilesWithMaxCount" not in rule, f"{name} invalid activation rule")
    print(f"::notice::Verified IPA GaN {version} ({build}), arm64 iPhoneOS {minimum}, Share, Action, document types, icon and CRC")


if __name__ == "__main__":
    verify(sys.argv[1])
