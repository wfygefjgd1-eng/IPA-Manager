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


def verify(path):
    project = Path("project.yml").read_text()
    version = re.search(r'MARKETING_VERSION: "([^"]+)"', project)[1]
    build = re.search(r'CURRENT_PROJECT_VERSION: "(\d+)"', project)[1]
    if os.getenv("GITHUB_REF_TYPE") == "tag":
        require(os.environ["GITHUB_REF_NAME"] == f"v{version}", "Tag and IPA version differ")
    require(version.endswith(f".{build}"), "Build and marketing versions differ")

    catalog = Path("Sources/Assets.xcassets")
    check_png((catalog / "AppIcon.appiconset/AppIcon.png").read_bytes(), 1024, require_rgb=True)
    app = "Payload/IPA GaN.app/"
    bundle = "com.ipamanager.app"
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(archive.testzip() is None, "IPA CRC failed")
        require(names[0] == "Payload/" and all(n == "Payload/" or n.startswith(app) for n in names),
                "Expected exactly one Payload/IPA GaN.app")
        require(len(names) == len(set(names)), "Duplicate entries in IPA")
        require(not any(n.endswith((".p12", ".mobileprovision", ".xctest", ".ipa")) or
                        "/SigningFixtures/" in n for n in names), "Unexpected signing or test files in IPA")

        def check_info(folder, name, display_name, identifier):
            info = plistlib.loads(archive.read(folder + "Info.plist"))
            for key, expected in {
                "CFBundleDisplayName": display_name, "CFBundleName": name,
                "CFBundleIdentifier": identifier, "CFBundleShortVersionString": version,
                "CFBundleVersion": build, "CFBundleSupportedPlatforms": ["iPhoneOS"],
            }.items():
                require(info.get(key) == expected, f"{folder} unexpected {key} = {info.get(key)}")
            require(archive.getinfo(folder + info["CFBundleExecutable"]).file_size > 0,
                    f"{folder} executable missing")
            return info

        info = check_info(app, "IPA GaN", "IPA GaN", bundle)
        require(info["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon" and
                app + "Assets.car" in names, "App icon missing")
        check_png(archive.read(app + "AppIcon60x60@2x.png"), 120)
        require("audio" in info["UIBackgroundModes"], "Background install mode missing")
        require(info["UIFileSharingEnabled"] and not info["LSSupportsOpeningDocumentsInPlace"] and
                not info["UISupportsDocumentBrowser"], "Document handoff changed")
        require(any("ipamanager" in item["CFBundleURLSchemes"] for item in info["CFBundleURLTypes"]),
                "Import URL scheme missing")
        types = {t for item in info["CFBundleDocumentTypes"] for t in item["LSItemContentTypes"]}
        require({"com.ipamanager.ipa", "public.zip-archive", "public.data"} <= types, "Document types missing")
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
    print(f"::notice::Verified IPA GaN {version} ({build}), iPhoneOS, Share, Action, document types, icon and CRC")


if __name__ == "__main__":
    verify(sys.argv[1])
