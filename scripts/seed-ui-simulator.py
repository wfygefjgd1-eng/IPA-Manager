#!/usr/bin/env python3
"""Seed only the temporary test simulator, using the same JSON layout as build 220."""

import json
import plistlib
import sys
import time
import uuid
from pathlib import Path


def seed(container):
    if "CoreSimulator" not in container.parts or not (container / "Documents/Signed/Interface-Sample.ipa").is_file():
        raise ValueError("Expected the prepared UI test simulator container")
    path = container / "Library/Preferences/com.ipamanager.app.plist"
    path.parent.mkdir(parents=True, exist_ok=True)
    values = plistlib.loads(path.read_bytes()) if path.is_file() else {}
    now = time.time() - 978307200  # JSONEncoder.Date uses 2001-01-01 UTC.
    # Display metadata only. No private key, real certificate or live download.
    values["stored_certificates"] = json.dumps([{
        "id": str(uuid.uuid4()), "name": "测试证书", "teamID": "LOCALTEST1",
        "commonName": "", "organization": "IPA GaN", "isPasswordProtected": False,
        "startDate": now - 86400, "expireDate": now + 30 * 86400,
    }]).encode()
    values["stored_download_tasks"] = json.dumps([{
        "id": str(uuid.uuid4()), "fileName": f"Sample-{i:02d}.ipa",
        "url": f"https://example.invalid/sample-{i}.ipa",
        "totalBytes": 50 * 1024 * 1024, "receivedBytes": (i * 7 % 49 + 1) * 1024 * 1024,
        "createdAt": now - i, "status": "paused",
    } for i in range(1, 25)]).encode()
    values["saved_bookmarks"] = json.dumps([{
        "id": str(uuid.uuid4()), "url": "https://docs.example.invalid/help",
        "title": "使用指南", "icon": "bookmark.fill", "isPreset": False,
    }]).encode()
    values["browser_history_v1"] = json.dumps([{
        "id": str(uuid.uuid4()), "url": f"https://{host}/guide",
        "title": title, "visitedAt": now - age,
    } for host, title, age in [
        ("docs.example.invalid", "如何导入本地安装包", 2700),
        ("help.example.invalid", "证书和描述文件使用说明", 86400),
        ("apps.example.invalid", "应用版本与更新记录", 172800),
    ]]).encode()
    path.write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))


if __name__ == "__main__":
    seed(Path(sys.argv[1]).resolve())
