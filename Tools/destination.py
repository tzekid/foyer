"""Choose an unambiguous paired physical Apple TV and a valid signing team."""

import base64
import hashlib
import json
import os
import re
import subprocess
import sys


def hardware(device):
    return device.get("properties", {}).get("hardware") or device.get("hardwareProperties", {})


def choose(devices):
    selected = os.getenv("TV_ID")
    candidates = []
    for device in devices:
        hw = hardware(device)
        conn = device.get("properties", {}).get("connection") or device.get("connectionProperties", {})
        if not hw.get("productType", "").startswith("AppleTV") or not hw.get("udid"):
            continue
        if device.get("visibilityClass") == "simulators" or conn.get("transportType") == "sameMachine":
            continue
        # CoreDevice 27.3 omits reality on a network-paired Apple TV 4K.
        # Require a hardware chip ID and a physical network link in that case.
        reality = hw.get("reality")
        if reality is None:
            if not hw.get("ecid") or conn.get("transportType") != "localNetwork":
                continue
        elif reality != "physical":
            continue
        if conn.get("pairingState") != "paired":
            continue
        if not selected or selected in [device["identifier"], hw["udid"]]:
            candidates.append(device)
    if not candidates:
        sys.exit(
            "Pair the physical Apple TV in Xcode. On the TV, open Settings → Remotes and Devices → Remote App and Devices."
        )
    if len(candidates) != 1:
        sys.exit("Multiple TVs are paired. Set TV_ID to the desired CoreDevice ID.")
    candidate = candidates[0]
    system = candidate.get("properties", {}).get("software") or candidate.get("deviceProperties", {})
    os_version = system.get("osVersionNumber")
    if isinstance(os_version, dict):
        os_version = os_version.get("stringValue")
    if os_version and int(os_version.split(".")[0]) < 26:
        sys.exit("Foyer currently targets tvOS 26 or newer.")
    return candidate


def development_team():
    explicit = os.getenv("TEAM_ID")
    if explicit and re.fullmatch("[A-Z0-9]{10}", explicit):
        return explicit
    identities = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"]).decode()
    certificates = subprocess.check_output(
        ["security", "find-certificate", "-a", "-c", "Apple Development", "-p"]
    )
    teams = set()
    for pem in re.findall(
        b"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", certificates, re.DOTALL
    ):
        der = base64.b64decode(b"".join(pem.splitlines()[1:-1]))
        if hashlib.sha1(der).hexdigest().upper() not in identities:
            continue
        subject = subprocess.check_output(["openssl", "x509", "-noout", "-subject"], input=pem).decode()
        match = re.search("OU[ =]+([A-Z0-9]{10})", subject)
        if match:
            teams.add(match[1])
    if len(teams) != 1:
        sys.exit("Select your Apple Development team with TEAM_ID.")
    return teams.pop()


if __name__ == "__main__":
    with open(sys.argv[1]) as f:
        tv = choose(json.load(f)["result"]["devices"])
    print(hardware(tv)["udid"])
    print(tv["identifier"])
    print(development_team())
