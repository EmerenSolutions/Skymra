"""Pinned inputs and exact layout of the arm64 distribution framework."""

import base64
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys

VERSION = "2.11.2"
SHA256 = "5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528"
LICENSE = "389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe"
FEED = "https://raw.githubusercontent.com/EmerenSolutions/Skymra/updates/appcast.xml"
FRAMEWORK = "Contents/Frameworks/Sparkle.framework"
B = FRAMEWORK + "/Versions/B"
BINARIES = [B + suffix for suffix in ("/Autoupdate", "/Updater.app/Contents/MacOS/Updater", "/Sparkle")]
LINKS = {FRAMEWORK + "/" + name: "Versions/Current/" + name
         for name in ("Sparkle", "Resources", "Autoupdate", "Updater.app")}
LINKS[FRAMEWORK + "/Versions/Current"] = "B"
LOCALES = ("de he ar el ja fa uk zh_CN nb es is sl da it sk sv cs ko Base hu zh_HK tr pl "
           "zh_TW pt-BR vi ru fr fi nl th nn pt-PT ro hr ca").split()


def settings():
    key = os.environ.get("SKYMRA_PUBLIC_KEY", "")
    if len(base64.b64decode(key, validate=True)) != 32:
        raise SystemExit("Set SKYMRA_PUBLIC_KEY to the Sparkle public key")
    return dict(SUPublicEDKey=key, SUFeedURL=FEED, SUEnableAutomaticChecks=True,
                SUScheduledCheckInterval=86400, SUEnableSystemProfiling=False, SUAllowsAutomaticUpdates=False,
                SUAutomaticallyUpdate=False, SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True,
                SURequireFeedBundleIdentifier=True, SUAllowsKeyRotationBeforeExtraction=False)


def layout():
    files = ["Contents/Resources/Sparkle-LICENSE", B + "/_CodeSignature/CodeResources"]
    files += [B + "/Updater.app/Contents/" + name for name in ("Info.plist", "PkgInfo", "_CodeSignature/CodeResources")]
    files += [B + "/Resources/" + name for name in (
        "ReleaseNotesColorStyle.css", "SUUpdatePermissionPrompt.nib", "SUUpdateAlert.nib", "Info.plist")]
    files += [B + f"/Resources/{locale}.lproj/Sparkle.strings" for locale in LOCALES]
    modes = {path: stat.S_IFREG | 0o644 for path in files}
    modes.update({path: stat.S_IFREG | 0o755 for path in BINARIES})
    modes.update({path: stat.S_IFLNK | 0o755 for path in LINKS})
    for name in list(modes):
        for parent in Path(name).parents:
            if parent != Path("."):
                modes[str(parent) + "/"] = stat.S_IFDIR | 0o755
    return modes


def unpack(destination):
    archive = Path(os.environ.get("SKYMRA_SPARKLE_ARCHIVE", ""))
    if not archive.is_absolute() or hashlib.sha256(archive.read_bytes()).hexdigest() != SHA256:
        raise SystemExit(f"Expected verified absolute SKYMRA_SPARKLE_ARCHIVE for Sparkle {VERSION}")
    destination.mkdir()
    subprocess.run(["tar", "-xf", archive, "-C", destination], check=True)


def embed(source, app, identity):
    info = app / "Contents/Info.plist"
    info.write_bytes(plistlib.dumps({**plistlib.loads(info.read_bytes()), **settings()}))
    shutil.copyfile(source / "LICENSE", app / "Contents/Resources/Sparkle-LICENSE")
    shutil.copytree(source / "Sparkle.framework", app / FRAMEWORK, symlinks=True,
                    ignore=shutil.ignore_patterns("Headers", "PrivateHeaders", "Modules", "XPCServices"))
    for binary in BINARIES:
        subprocess.run(["lipo", app / binary, "-thin", "arm64", "-output", app / binary], check=True)
    for target in (B + "/Autoupdate", B + "/Updater.app", FRAMEWORK):
        subprocess.run(["codesign", "-fs", identity, "--timestamp=none", "--options", "runtime", app / target], check=True)


if __name__ == "__main__":
    directory = Path(sys.argv[1])
    unpack(directory)
    embed(directory, Path(sys.argv[2]), sys.argv[3])
