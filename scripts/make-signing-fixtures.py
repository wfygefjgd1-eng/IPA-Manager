#!/usr/bin/env python3
"""Generate short-lived, offline test inputs for the simulator's real signing flow."""

import datetime
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path


def generate(ipa, output):
    output.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as work:
        def openssl(*args):
            subprocess.run(["openssl", *args], cwd=work, check=True)

        root = Path(work)
        common = ["-newkey", "rsa:2048", "-nodes", "-days", "1"]
        openssl("req", "-x509", *common, "-subj", "/CN=Temporary QA/OU=LOCALTEST1/O=Offline",
                "-keyout", "ca.key", "-out", "ca.pem")
        openssl("req", "-new", "-newkey", "rsa:2048", "-nodes",
                "-subj", "/CN=IPA GaN Offline QA/OU=LOCALTEST1/O=Offline",
                "-keyout", "qa.key", "-out", "qa.csr")
        openssl("x509", "-req", "-in", "qa.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                "-CAcreateserial", "-out", "qa.pem", "-days", "1")
        openssl("x509", "-in", "qa.pem", "-outform", "DER", "-out", "qa.der")
        # Apple Security.framework and OpenSSL both read this test P12 format.
        openssl("pkcs12", "-export", "-inkey", "qa.key", "-in", "qa.pem", "-certfile", "ca.pem",
                "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES", "-macalg", "sha1",
                "-out", "qa.p12", "-passout", "pass:offline-test")

        now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        profile = {
            "Name": "Offline test only", "UUID": str(uuid.uuid4()),
            "TeamIdentifier": ["LOCALTEST1"], "AppIDName": "Fixture",
            "ApplicationIdentifierPrefix": ["LOCALTEST1"],
            "DeveloperCertificates": [(root / "qa.der").read_bytes()],
            "CreationDate": now, "ExpirationDate": now + datetime.timedelta(hours=1),
            "Entitlements": {
                "application-identifier": "LOCALTEST1.*",
                "com.apple.developer.team-identifier": "LOCALTEST1",
                "com.apple.security.application-groups": ["group.com.ipamanager.app"],
                "get-task-allow": True,
            },
        }
        (root / "qa.plist").write_bytes(plistlib.dumps(profile))
        openssl("cms", "-sign", "-in", "qa.plist", "-binary", "-outform", "DER",
                "-signer", "ca.pem", "-inkey", "ca.key", "-out", "qa.mobileprovision", "-nodetach")
        for filename in ["qa.p12", "qa.mobileprovision"]:
            shutil.copy(root / filename, output / filename)
        shutil.copy(ipa, output / "device.ipa")


if __name__ == "__main__":
    os.umask(0o077)
    generate(Path(sys.argv[1]), Path(sys.argv[2] if len(sys.argv) > 2 else "Tests/SigningFixtures"))
