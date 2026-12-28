#!/usr/bin/env python3
"""Extract only explicitly named simulator screenshots, never the test bundle."""

import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def export(bundle, destination):
    destination.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory) / "attachments"
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments",
                        "--path", str(bundle), "--output-path", str(folder)], check=True)
        manifest = json.loads((folder / "manifest.json").read_text())
        for test in manifest:
            for item in test["attachments"]:
                match = re.search(r"IPAGaN-(Home|Library|Downloads|DownloadsScrolled|Browser|Bookmarked|Bookmarks|History|Certificates|Collapsed|Settings|LocalInstall|Detail|Selection)\b",
                                  item["suggestedHumanReadableName"].replace("_", " "))
                if match:
                    source = folder / item["exportedFileName"]
                    shutil.copyfile(source, destination / (match[1] + source.suffix))
        print("Exported UI captures:", sorted(f.name for f in destination.iterdir()))


if __name__ == "__main__":
    export(Path(sys.argv[1]), Path(sys.argv[2]))
