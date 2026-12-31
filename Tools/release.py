#!/usr/bin/env python3
"""Build once, submit explicitly, then package the accepted Skymra archive."""

import argparse
import datetime
import hashlib
from itertools import chain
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
import sparkle

ROOT = Path(__file__).resolve().parents[1]
APP_ID = "io.emeren.skymra"
APP = "Skymra.app"
ARCHIVE = "Skymra.xcarchive"

# Keep the distribution layout explicit. A signed bundle can still contain
# unexpected files, and its signature does not guarantee Unix permissions.
DIRECTORY = stat.S_IFDIR | 0o755
DATA = stat.S_IFREG | 0o644
BUNDLE_MODES = {
    f"{APP}/": DIRECTORY,
    f"{APP}/Contents/": DIRECTORY,
    f"{APP}/Contents/Info.plist": DATA,
    f"{APP}/Contents/CodeResources": DATA,
    f"{APP}/Contents/_CodeSignature/": DIRECTORY,
    f"{APP}/Contents/_CodeSignature/CodeResources": DATA,
    f"{APP}/Contents/MacOS/": DIRECTORY,
    f"{APP}/Contents/MacOS/Skymra": stat.S_IFREG | 0o755,
    f"{APP}/Contents/Resources/": DIRECTORY,
    f"{APP}/Contents/Resources/LICENSE": DATA,
    f"{APP}/Contents/Resources/Skymra.icns": DATA,
    f"{APP}/Contents/Resources/Scenes.lzma": DATA,
}
BUNDLE_MODES.update({f"{APP}/{name}": mode for name, mode in sparkle.layout().items()})
LINKS = {f"{APP}/{name}": target for name, target in sparkle.LINKS.items()}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True, stderr=subprocess.STDOUT).strip()


def version():
    value = plistlib.loads((ROOT / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value), "Expected MAJOR.MINOR.PATCH")
    return value


def workspace():
    return Path.home() / "Library/Developer/Skymra/Releases" / version()


def clean_commit(*, check_remote=True):
    require(not output("git", "status", "--porcelain", "--untracked-files=all"),
            "Use a clean checkout of the tested commit")
    tag = "v" + version()
    require(not output("git", "tag", "--list", tag), f"Local tag {tag} already exists")
    if check_remote:
        require(not output("git", "ls-remote", "--refs", "--tags", "origin", "refs/tags/" + tag),
                f"Remote tag {tag} already exists")
    return output("git", "rev-parse", "HEAD")


def check_app(app, team, build, *, distribution):
    """Check the signature on disk at each signing boundary, including the final ZIP."""
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    expected = {"CFBundleIdentifier": APP_ID, "CFBundleExecutable": "Skymra",
                "CFBundleShortVersionString": version(), "CFBundleVersion": str(build)}
    expected.update(sparkle.settings())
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
    require(hashlib.sha256((contents / "Resources/Sparkle-LICENSE").read_bytes()).hexdigest() == sparkle.LICENSE,
            "Sparkle license mismatch")
    for relative in sparkle.BINARIES:
        require(output("lipo", "-archs", app / relative) == "arm64", "Unexpected nested architecture")
        nested = output("codesign", "-dv", "--verbose=4", app / relative)
        values = dict(line.split("=", 1) for line in reversed(nested.splitlines()) if "=" in line)
        require(values.get("TeamIdentifier") == team and values.get("Authority") == fields["Authority"]
                and re.search(r"flags=\S*\([^)]*\bruntime\b", nested)
                and (not distribution or values.get("Timestamp")), f"Incorrect signature: {relative}")
    if distribution:
        require(fields.get("Timestamp"), "Missing secure timestamp")
        subprocess.run(["xcrun", "stapler", "validate", app], check=True)
        subprocess.run(["spctl", "--assess", "--type", "execute", app], check=True)
        subprocess.run(["syspolicy_check", "distribution", app], check=True)
    return fields


def prepare(team, last_build):
    require(0 <= last_build < 999999999, "Invalid previous build")
    commit = clean_commit()
    require(os.environ.get("SIGN_IDENTITY", "-") not in ("", "-"), "Set SIGN_IDENTITY to an Apple Development identity")
    sparkle.settings()
    require(os.environ.get("SKYMRA_SPARKLE_ARCHIVE"), "Set SKYMRA_SPARKLE_ARCHIVE")
    # git archive omits this checkout's ignored counter. build.sh also checks
    # the shared cache and any installed copies.
    local = ROOT / "build-number.txt"
    if local.is_file():
        value = local.read_text().strip()
        require(re.fullmatch(r"[0-9]{1,9}", value) and int(value) < 999999999, "Invalid local build number")
        last_build = max(last_build, int(value))
    work = workspace()
    # Reserve one version across all worktrees before building or signing.
    try:
        work.mkdir(parents=True, mode=0o700)
    except FileExistsError:
        raise SystemExit(f"Release workspace already exists. Inspect {work} before continuing.")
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


def bundle_contents(app, *, normalize=False):
    """Check every entry and hash the files. Only adjust the temporary Xcode export."""
    modes = {}
    digests = {}
    for path in chain([app], app.rglob("*")):
        info = path.lstat()
        name = path.relative_to(app.parent).as_posix()
        if name in LINKS:
            require(stat.S_ISLNK(info.st_mode) and os.readlink(path) == LINKS[name], f"Unexpected symlink: {name}")
            if normalize:
                os.lchmod(path, stat.S_IMODE(BUNDLE_MODES[name]))
            modes[name] = path.lstat().st_mode
            require(modes[name] == BUNDLE_MODES[name], f"Incorrect permissions: {name}")
            continue
        if stat.S_ISDIR(info.st_mode):
            name += "/"
        else:
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, f"Expected regular file: {name}")
        require(name in BUNDLE_MODES, f"Unexpected app entry: {name}")
        if normalize:
            path.chmod(stat.S_IMODE(BUNDLE_MODES[name]))
        modes[name] = path.lstat().st_mode
        require(modes[name] == BUNDLE_MODES[name], f"Incorrect permissions: {name}")
        if stat.S_ISREG(info.st_mode):
            digests[name] = hashlib.sha256(path.read_bytes()).digest()
    require(modes == BUNDLE_MODES, "Incomplete app bundle")
    return digests


def verify(path, team, build, *, expected=None):
    require(path.name == f"Skymra-{version()}-arm64.zip", "Unexpected release filename")
    sidecar = path.with_suffix(".zip.sha256")
    require(all(stat.S_ISREG(p.lstat().st_mode) for p in (path, sidecar)), "Expected regular release files")
    require(sidecar.read_text() == checksum(path), "Checksum mismatch")
    with zipfile.ZipFile(path) as archive:
        seen = set()
        for entry in archive.infolist():
            name = entry.orig_filename
            require(name not in seen and BUNDLE_MODES.get(name) == entry.external_attr >> 16
                    and (not entry.is_dir() or entry.file_size == 0),
                    f"Unexpected ZIP entry or permissions: {name}")
            if name in LINKS:
                target = LINKS[name].encode()
                require(entry.file_size == len(target) and archive.read(entry) == target, f"Unexpected ZIP link: {name}")
            seen.add(name)
        require(seen == BUNDLE_MODES.keys(), "Incomplete ZIP")
    with tempfile.TemporaryDirectory() as tmp:
        # ditto recreates links with the caller's umask. The parent is private.
        subprocess.run(["ditto", "-x", "-k", path, tmp], check=True, umask=0o022)
        app = Path(tmp) / APP
        require(list(Path(tmp).iterdir()) == [app], "Unexpected files beside extracted app")
        contents = bundle_contents(app)
        require(expected is None or contents == expected, "Packaged files differ from approved app")
        return check_app(app, team, build, distribution=True)["CDHash"]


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
        contents = bundle_contents(app, normalize=True)
        approved = check_app(app, team, build, distribution=True)
        staging = Path(tmp) / "assets"
        staging.mkdir()
        path = staging / f"Skymra-{version()}-arm64.zip"
        subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", app, path], check=True)
        path.with_suffix(".zip.sha256").write_text(checksum(path))
        require(verify(path, team, build, expected=contents) == approved["CDHash"],
                "Packaged code differs from approved app")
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
        prepare(args.team, args.last_build)
    elif args.action == "verify":
        require(args.build > 0, "Invalid build")
        print("Verified CDHash", verify(args.zip.absolute(), args.team, args.build))
    else:
        work = args.directory.resolve()
        original = workspace()
        require(work == original.resolve() and not original.is_symlink(),
                "Use the original release workspace for this version")
        manifest = json.loads((work / "release.json").read_text())
        commit = clean_commit(check_remote=args.action == "submit")
        require(manifest["commit"] == commit and manifest["version"] == version(),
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
