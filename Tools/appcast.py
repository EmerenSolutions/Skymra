"""Prepare one signed stable feed locally, after verifying the final ZIP."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

import release
import sparkle


def feed(archive, build, notes, signature):
    version = release.version()
    release.require(not version.startswith("0.") and 0 < len(notes) <= 1200, "Expected stable version and short notes")
    root = ET.Element("rss", {"version": "2.0", "xmlns:sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "Skymra"
    ET.SubElement(channel, "sparkle:bundleIdentifier").text = release.APP_ID
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Skymra " + version
    ET.SubElement(item, "sparkle:version").text = str(build)
    ET.SubElement(item, "sparkle:shortVersionString").text = version
    ET.SubElement(item, "sparkle:minimumSystemVersion").text = "27.0"
    ET.SubElement(item, "description", {"sparkle:format": "plain-text"}).text = notes
    url = f"https://github.com/EmerenSolutions/Skymra/releases/download/v{version}/{archive.name}"
    ET.SubElement(item, "enclosure", {"sparkle:edSignature": signature, "length": str(archive.stat().st_size),
                                      "type": "application/octet-stream", "url": url})
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def main():
    release.require(not os.getenv("CI") and len(sys.argv) == 5,
                    "Usage outside CI: appcast.py ZIP TEAM BUILD NOTES.txt")
    archive, team, build, notes = Path(sys.argv[1]), sys.argv[2], int(sys.argv[3]), Path(sys.argv[4])
    release.verify(archive, team, build)
    output = archive.parent / "appcast.xml"
    with tempfile.TemporaryDirectory() as tmp:
        sdk = Path(tmp) / "sdk"
        sparkle.unpack(sdk)
        account = ["--account", release.APP_ID]
        key = subprocess.check_output([sdk / "bin/generate_keys", *account, "-p"], text=True).strip()
        release.require(key == sparkle.settings()["SUPublicEDKey"], "Signing key does not match the app")
        sign = [sdk / "bin/sign_update", *account]
        signature = subprocess.check_output([*sign, "-p", archive], text=True).strip()
        subprocess.run([*sign, "--verify", archive, signature], check=True)
        path = Path(tmp) / "appcast.xml"
        path.write_bytes(feed(archive, build, notes.read_text().strip(), signature))
        subprocess.run([*sign, path], check=True)
        subprocess.run([*sign, "--verify", path], check=True)
        with output.open("xb") as result:
            result.write(path.read_bytes())


if __name__ == "__main__":
    main()
