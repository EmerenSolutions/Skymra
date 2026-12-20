#!/usr/bin/env python3
"""Build once, submit explicitly, then package the accepted Skymra archive."""

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
APP_ID = "io.emeren.skymra"
APP = "Skymra.app"
ARCHIVE = "Skymra.xcarchive"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True, stderr=subprocess.STDOUT).strip()


def version():
    value = plistlib.loads((ROOT / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value), "Expected MAJOR.MINOR.PATCH")
    return value


def clean_commit():
    require(not output("git", "status", "--porcelain"), "Use a clean checkout of the tested commit")
    require(not output("git", "tag", "--list", "v" + version()), "Version already tagged")
    return output("git", "rev-parse", "HEAD")


def check_app(app, team, build, *, distribution):
    """Check the signature on disk at each signing boundary, including the final ZIP."""
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    expected = {"CFBundleIdentifier": APP_ID, "CFBundleExecutable": "Skymra",
                "CFBundleShortVersionString": version(), "CFBundleVersion": str(build)}
    for key, value in expected.items():
        require(info.get(key) == value, f"Expected {key} {value}")
    binary = contents / "MacOS/Skymra"
    require(os.access(binary, os.X_OK) and output("lipo", "-archs", binary) == "arm64", "Expected arm64 executable")
    require((contents / "Resources/LICENSE").read_bytes() == (ROOT / "LICENSE").read_bytes(), "License mismatch")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    subprocess.run(["bash", ROOT / "Tools/check-location.sh", app], check=True)
    details = output("codesign", "-dv", "--verbose=4", app)
    authority = "Developer ID Application" if distribution else "Apple Development"
    # First Authority is the leaf signer, followed by intermediate and root certificates.
    fields = dict(line.split("=", 1) for line in reversed(details.splitlines()) if "=" in line)
    require(fields.get("TeamIdentifier") == team, "Unexpected signing team")
    require(fields.get("Identifier") == APP_ID, "Unexpected signed identifier")
    require(fields.get("Authority", "").startswith(authority + ": "), f"Expected {authority} signature")
    require(fields.get("CDHash"), "Missing code directory hash")
    require(re.search(r"flags=\S*\([^)]*\bruntime\b", details), "Missing hardened runtime")
    if distribution:
        require(fields.get("Timestamp"), "Missing secure timestamp")
        subprocess.run(["xcrun", "stapler", "validate", app], check=True)
        subprocess.run(["spctl", "--assess", "--type", "execute", app], check=True)
        subprocess.run(["syspolicy_check", "distribution", app], check=True)
    return fields


def prepare(team, last_build):
    commit = clean_commit()
    require(os.environ.get("SIGN_IDENTITY", "-") not in ("", "-"), "Set SIGN_IDENTITY to an Apple Development identity")
    work = Path.home() / "Library/Developer/Skymra/Releases" / version()
    work.mkdir(parents=True, mode=0o700, exist_ok=False)
    print(f"Private release directory: {work}", flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp)
        # Exclude ignored files, other checkouts' edits and local signing material.
        tree = subprocess.check_output(["git", "archive", commit], cwd=ROOT)
        subprocess.run(["tar", "-xf", "-"], cwd=source, input=tree, check=True)
        subprocess.run(["./Tools/quality.sh"], cwd=source, check=True)
        subprocess.run(["./test.sh"], cwd=source, check=True)
        (source / "build-number.txt").write_text(str(last_build))
        built = Path(subprocess.check_output(["./build.sh"], cwd=source, text=True).strip())
        build = int((source / "build-number.txt").read_text())
    require(build > last_build, "Build number did not advance")
    archive = work / ARCHIVE
    app = archive / "Products/Applications" / APP
    app.parent.mkdir(parents=True)
    subprocess.run(["ditto", built, app], check=True)
    signed = check_app(app, team, build, distribution=False)
    properties = dict(ApplicationPath="Applications/" + APP, Architectures=["arm64"],
                      CFBundleIdentifier=APP_ID, CFBundleShortVersionString=version(),
                      CFBundleVersion=str(build), Team=team, SigningIdentity=signed["Authority"])
    metadata = dict(ArchiveVersion=2, Name="Skymra", SchemeName="Skymra", CreationDate=datetime.datetime.utcnow(),
                    ApplicationProperties=properties)
    (archive / "Info.plist").write_bytes(plistlib.dumps(metadata))
    manifest = dict(commit=commit, team=team, version=version(), build=build, cdhash=signed["CDHash"])
    (work / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Prepared {commit} build {build}. No submission made.")


def checked_archive(work, manifest):
    archive = work / ARCHIVE
    signed = check_app(archive / "Products/Applications" / APP, manifest["team"], manifest["build"], distribution=False)
    require(manifest["cdhash"] == signed["CDHash"], "Archive changed after preparation")
    return archive


def submit(work, manifest):
    archive = checked_archive(work, manifest)
    options = dict(method="developer-id", signingStyle="automatic", teamID=manifest["team"], destination="upload",
                   manageAppVersionAndBuildNumber=False, uploadSymbols=False)
    # A connection failure can leave a successful upload. Never retry automatically.
    (work / "submission-started").touch(exist_ok=False)
    config = work / "ExportOptions.plist"
    config.write_bytes(plistlib.dumps(options))
    subprocess.run(["xcodebuild", "-exportArchive", "-archivePath", archive, "-exportPath", work / "Export",
                    "-exportOptionsPlist", config], check=True)
    print("Submitted. Use finish with the same directory.")


def checksum(path):
    return hashlib.sha256(path.read_bytes()).hexdigest() + "  " + path.name + "\n"


def verify(path, team, build):
    require(path.name == f"Skymra-{version()}-arm64.zip", "Unexpected release filename")
    require(path.with_suffix(".zip.sha256").read_text() == checksum(path), "Checksum mismatch")
    with zipfile.ZipFile(path) as archive:
        for entry in archive.infolist():
            parts = Path(entry.filename).parts
            require(parts and parts[0] == APP and ".." not in parts and not stat.S_ISLNK(entry.external_attr >> 16),
                    "Unexpected ZIP entry")
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["ditto", "-x", "-k", path, tmp], check=True)
        return check_app(Path(tmp) / APP, team, build, distribution=True)["CDHash"]


def finish(work, manifest):
    require((work / "submission-started").exists(), "Submit the prepared archive first")
    team, build = manifest["team"], manifest["build"]
    assets = work / "assets"
    require(not assets.exists(), "Assets already exist. Use verify.")
    archive = checked_archive(work, manifest)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        export = Path(tmp) / "Accepted"
        result = subprocess.run(["xcodebuild", "-exportNotarizedApp", "-archivePath", archive,
                                 "-exportPath", export], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        print(result.stdout)
        if result.returncode and "is processing" in result.stdout:
            raise SystemExit(75)
        result.check_returncode()
        app = export / APP
        approved = check_app(app, team, build, distribution=True)
        staging = Path(tmp) / "assets"
        staging.mkdir()
        path = staging / f"Skymra-{version()}-arm64.zip"
        subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", app, path], check=True)
        path.with_suffix(".zip.sha256").write_text(checksum(path))
        require(verify(path, team, build) == approved["CDHash"], "Packaged code differs from approved app")
        staging.rename(assets)
    print(f"Verified release assets: {assets}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="action", required=True)
    prep = modes.add_parser("prepare", help="Test, build and archive the clean checkout locally")
    prep.add_argument("team")
    prep.add_argument("--last-build", type=int, required=True)
    for action, description in (("submit", "Upload the prepared archive to Apple once"),
                                ("finish", "Export and package the accepted archive")):
        modes.add_parser(action, help=description).add_argument("directory", type=Path)
    check = modes.add_parser("verify", help="Check a downloaded ZIP and the adjacent .sha256 file")
    check.add_argument("zip", type=Path)
    check.add_argument("team")
    check.add_argument("build", type=int)
    args = parser.parse_args()
    if args.action != "verify":
        require(not os.getenv("CI"), "Release preparation and submission are local operations")
    if args.action in ("prepare", "verify"):
        require(re.fullmatch("[A-Z0-9]{10}", args.team), "Expected a ten-character Apple team ID")
    if args.action == "prepare":
        require(0 <= args.last_build < 999999999, "Invalid previous build")
        prepare(args.team, args.last_build)
    elif args.action == "verify":
        require(args.build > 0, "Invalid build")
        print("Verified CDHash", verify(args.zip.resolve(), args.team, args.build))
    else:
        work = args.directory.resolve()
        manifest = json.loads((work / "release.json").read_text())
        require(manifest["commit"] == clean_commit() and manifest["version"] == version(),
                "Return to the exact commit used for prepare")
        if args.action == "submit":
            submit(work, manifest)
        else:
            finish(work, manifest)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.output or str(error))
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        sys.exit(str(error))
