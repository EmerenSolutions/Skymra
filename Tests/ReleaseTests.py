"""Offline release checks. No signing identities, Apple requests or live app launches."""

import contextlib
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
import release
import sparkle
import appcast


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.team = "AB12345678"
        self.manifest = dict(build=24, team=self.team, cdhash="archive")
        self.path = self.work / f"Skymra-{release.version()}-arm64.zip"
        self.app = self.work / release.APP
        env = patch.dict(os.environ, SKYMRA_PUBLIC_KEY="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
                         SKYMRA_SPARKLE_ARCHIVE="/test/fixture")
        env.start()
        self.addCleanup(env.stop)
        license_digest = patch.object(sparkle, "LICENSE", release.hashlib.sha256(b"fixture").hexdigest())
        license_digest.start()
        self.addCleanup(license_digest.stop)
        contents = self.app / "Contents"
        (contents / "Resources").mkdir(parents=True)
        (contents / "Resources/LICENSE").write_bytes((release.ROOT / "LICENSE").read_bytes())
        (contents / "_CodeSignature").mkdir()
        for resource in ("Resources/Skymra.icns", "Resources/Scenes.lzma", "CodeResources", "_CodeSignature/CodeResources"):
            (contents / resource).write_bytes(b"fixture")
        (contents / "MacOS").mkdir()
        binary = contents / "MacOS/Skymra"
        binary.touch(mode=0o755)
        info = plistlib.loads((release.ROOT / "Info.plist").read_bytes())
        info["CFBundleVersion"] = "24"
        info.update(sparkle.settings())
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        for name, mode in sparkle.layout().items():
            path = self.app / name
            if stat.S_ISREG(mode):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"fixture")
            if stat.S_ISLNK(mode):
                path.symlink_to(sparkle.LINKS[name])

    def test_prepare_seeds_counter_and_records_the_exact_build(self):
        checkout = self.work / "checkout"
        checkout.mkdir()
        shutil.copyfile(release.ROOT / "Info.plist", checkout / "Info.plist")
        (checkout / "build-number.txt").write_text("23")

        def simulate_build(command, cwd, **kwargs):
            if command == ["git", "archive", "reviewed"]:
                return b"mock source"
            self.assertEqual(command, ["./build.sh"])
            counter = cwd / "build-number.txt"
            self.assertEqual(counter.read_text(), "23")
            counter.write_text("24")
            return str(self.app)

        development = {"Authority": "Apple Development: Example", "CDHash": "archive"}
        with patch.object(Path, "home", return_value=self.work), patch.dict(os.environ, SIGN_IDENTITY="Example"), \
                patch.object(release, "ROOT", checkout), patch.object(release, "clean_commit", return_value="reviewed"), \
                patch.object(release.subprocess, "check_output", side_effect=simulate_build), \
                patch.object(release.subprocess, "run") as run, \
                patch.object(release, "check_app", return_value=development), contextlib.redirect_stdout(io.StringIO()):
            release.prepare(self.team, 20)
            with self.assertRaisesRegex(SystemExit, "workspace already exists"):
                release.prepare(self.team, 24)
            self.assertEqual([call.args[0][0] for call in run.call_args_list],
                             ["tar", "./Tools/quality.sh", "./test.sh", "ditto"])
        work = self.work / "Library/Developer/Skymra/Releases" / release.version()
        self.assertEqual(stat.S_IMODE(work.stat().st_mode), 0o700)
        manifest = json.loads((work / "release.json").read_text())
        self.assertEqual(manifest, dict(self.manifest, commit="reviewed", version=release.version()))
        info = plistlib.loads((work / release.ARCHIVE / "Info.plist").read_bytes())["ApplicationProperties"]
        self.assertEqual(info["CFBundleVersion"], "24")
        self.assertEqual(info["SigningIdentity"], development["Authority"])
        self.assertEqual(info["Team"], self.team)

    def test_prepare_stops_before_build_on_remote_tag_or_dirty_checkout(self):
        with patch.object(release, "output") as output, patch.object(release.subprocess, "run") as run:
            output.side_effect = ["", "", "remote"]
            with self.assertRaisesRegex(SystemExit, "Remote tag"):
                release.prepare(self.team, 23)
            output.side_effect = ["?? new-file"]
            with self.assertRaisesRegex(SystemExit, "clean checkout"):
                release.prepare(self.team, 23)
            run.assert_not_called()

    def test_submit_checks_the_remote_again_and_refuses_a_copied_workspace(self):
        manifest = dict(self.manifest, commit="reviewed", version=release.version())
        (self.work / "release.json").write_text(json.dumps(manifest))
        tag = "v" + release.version()
        with patch.dict(os.environ, CI=""), patch.object(release, "workspace", return_value=self.work), \
                patch.object(release, "output") as output, patch.object(release, "submit") as submit, \
                patch.object(sys, "argv", ["release.py", "submit", str(self.work)]):
            output.side_effect = ["", "", "remote"]
            with self.assertRaisesRegex(SystemExit, "Remote tag"):
                release.main()
            output.assert_called_with("git", "ls-remote", "--refs", "--tags", "origin", "refs/tags/" + tag)
            output.side_effect = ["", "", subprocess.CalledProcessError(128, ["git", "ls-remote"])]
            with self.assertRaises(subprocess.CalledProcessError):
                release.main()
            output.side_effect = ["", tag]
            with self.assertRaisesRegex(SystemExit, "Local tag"):
                release.main()
            output.side_effect = ["", "", "", "different"]
            with self.assertRaisesRegex(SystemExit, "exact commit"):
                release.main()
            copied = self.work / "copy"
            copied.mkdir()
            shutil.copyfile(self.work / "release.json", copied / "release.json")
            sys.argv[-1] = str(copied)
            with self.assertRaisesRegex(SystemExit, "original release workspace"):
                release.main()
            submit.assert_not_called()

    def test_signature_contract(self):
        signature = "\n".join(["Identifier=io.emeren.skymra", "CodeDirectory flags=0x10000(runtime)",
                              "Authority=Developer ID Application: Example", "Authority=Root", "Timestamp=Today",
                              "TeamIdentifier=" + self.team, "CDHash=accepted"])
        with patch.object(release, "output") as output, patch.object(release.subprocess, "run") as run:
            output.side_effect = ["arm64", signature] * 4
            signed = release.check_app(self.app, self.team, 24, distribution=True)
            self.assertEqual(signed["CDHash"], "accepted")
            self.assertEqual([call.args[0][0] for call in run.call_args_list],
                             ["codesign", "bash", "xcrun", "spctl", "syspolicy_check"])
            output.side_effect = ["arm64", signature, "arm64", signature.replace(self.team, "WRONG")]
            with self.assertRaisesRegex(SystemExit, "Incorrect signature"):
                release.check_app(self.app, self.team, 24, distribution=True)
            for fragment in ("runtime", "Developer ID Application", self.team, "Timestamp", "CDHash"):
                with self.subTest(fragment=fragment), self.assertRaises(SystemExit):
                    output.side_effect = ["arm64", signature.replace(fragment, "invalid")] * 4
                    release.check_app(self.app, self.team, 24, distribution=True)

    def test_stable_feed(self):
        self.path.write_bytes(b"archive")
        xml = appcast.ET.fromstring(appcast.feed(self.path, 48, "A & B", "signature"))
        self.assertEqual(xml.findtext("channel/{*}bundleIdentifier"), release.APP_ID)
        item = xml.find("channel/item")
        self.assertEqual(item.findtext("{*}version"), "48")
        self.assertEqual(item.findtext("description"), "A & B")
        self.assertEqual(item.find("enclosure").get("length"), "7")
        with patch.object(release, "version", return_value="0.9.0"), self.assertRaises(SystemExit):
            appcast.feed(self.path, 48, "Prerelease", "signature")

    def test_framework_links_are_exact(self):
        name = next(iter(release.LINKS))
        path = self.work / name
        path.unlink()
        path.symlink_to("../../private")
        with self.assertRaisesRegex(SystemExit, "Unexpected symlink"):
            release.bundle_contents(self.app, normalize=True)
        with zipfile.ZipFile(self.path, "w") as archive:
            entry = zipfile.ZipInfo(name)
            entry.external_attr = release.BUNDLE_MODES[name] << 16
            archive.writestr(entry, b"../../private")
        self.path.with_suffix(".zip.sha256").write_text(release.checksum(self.path))
        with self.assertRaisesRegex(SystemExit, "Unexpected ZIP link"):
            release.verify(self.path, self.team, 24)

    def test_rejects_bad_checksum_and_extra_files_before_extraction(self):
        with zipfile.ZipFile(self.path, "w") as archive:
            archive.writestr("private.log", "must never be shipped")
        sha = self.path.with_suffix(".zip.sha256")
        sha.write_text("invalid")
        with self.assertRaisesRegex(SystemExit, "Checksum"):
            release.verify(self.path, self.team, 24)
        sha.write_text(release.checksum(self.path))
        with self.assertRaisesRegex(SystemExit, "ZIP entry"):
            release.verify(self.path, self.team, 24)

    def test_rejects_bad_zip_types_and_modes_before_extraction(self):
        for name, mode in (("Contents/", stat.S_IFDIR | 0o700),
                           ("Contents/MacOS/Skymra", stat.S_IFREG | 0o700),
                           ("Contents/Info.plist", stat.S_IFREG | 0o600),
                           ("Contents/Info.plist", stat.S_IFLNK | 0o644),
                           ("Contents/Info.plist", stat.S_IFIFO | 0o644)):
            with self.subTest(name=name, mode=mode):
                entry = zipfile.ZipInfo(release.APP + "/" + name)
                entry.external_attr = mode << 16
                with zipfile.ZipFile(self.path, "w") as archive:
                    archive.writestr(entry, b"")
                self.path.with_suffix(".zip.sha256").write_text(release.checksum(self.path))
                with patch.object(release.subprocess, "run") as run, self.assertRaisesRegex(SystemExit, "ZIP entry"):
                    release.verify(self.path, self.team, 24)
                run.assert_not_called()

    def test_rejects_duplicate_zip_entries(self):
        name = release.APP + "/Contents/Info.plist"
        with zipfile.ZipFile(self.path, "w") as archive:
            entry = zipfile.ZipInfo(name)
            entry.external_attr = (stat.S_IFREG | 0o644) << 16
            archive.writestr(entry, b"one")
            with self.assertWarns(UserWarning):
                archive.writestr(entry, b"two")
        self.path.with_suffix(".zip.sha256").write_text(release.checksum(self.path))
        with patch.object(release.subprocess, "run") as run, self.assertRaisesRegex(SystemExit, "ZIP entry"):
            release.verify(self.path, self.team, 24)
        run.assert_not_called()

    def test_staged_export_refuses_unexpected_files_and_links(self):
        extra = self.app / "Contents/Resources/private.log"
        extra.touch()
        with self.assertRaisesRegex(SystemExit, "Unexpected app entry"):
            release.bundle_contents(self.app, normalize=True)
        extra.unlink()
        asset = self.app / "Contents/Resources/Scenes.lzma"
        asset.unlink()
        with self.assertRaisesRegex(SystemExit, "Incomplete app"):
            release.bundle_contents(self.app, normalize=True)
        outside = self.work / "private"
        outside.touch(mode=0o600)
        asset.symlink_to(outside)
        with self.assertRaisesRegex(SystemExit, "regular file"):
            release.bundle_contents(self.app, normalize=True)
        self.assertEqual(stat.S_IMODE(outside.stat().st_mode), 0o600)

    def test_extracted_app_is_checked_independently_of_the_zip_header(self):
        expected = release.bundle_contents(self.app, normalize=True)
        subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", self.app, self.path], check=True)
        self.path.with_suffix(".zip.sha256").write_text(release.checksum(self.path))

        def extract(command, **kwargs):
            shutil.copytree(self.app, Path(command[-1]) / release.APP, symlinks=True)

        with patch.object(release.subprocess, "run", side_effect=extract), patch.object(release, "check_app") as check:
            file = self.app / "Contents/Resources/Scenes.lzma"
            file.chmod(0o600)
            with self.assertRaisesRegex(SystemExit, "permissions"):
                release.verify(self.path, self.team, 24, expected=expected)
            file.chmod(0o644)
            file.write_bytes(b"replaced")
            with self.assertRaisesRegex(SystemExit, "files differ"):
                release.verify(self.path, self.team, 24, expected=expected)
            check.assert_not_called()

    def test_ambiguous_upload_failure_blocks_second_submission(self):
        with patch.object(release, "check_app", return_value={"CDHash": "archive"}), \
                patch.object(release.subprocess, "run", side_effect=OSError("interrupted")) as run:
            with self.assertRaisesRegex(OSError, "interrupted"):
                release.submit(self.work, self.manifest)
            with self.assertRaises(FileExistsError):
                release.submit(self.work, self.manifest)
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0][:2], ["xcodebuild", "-exportArchive"])
        options = plistlib.loads((self.work / "ExportOptions.plist").read_bytes())
        self.assertEqual((options["method"], options["destination"], options["teamID"]),
                         ("developer-id", "upload", self.team))
        self.assertFalse(options["manageAppVersionAndBuildNumber"])

    def test_finish_refuses_changed_archive_before_export(self):
        (self.work / "submission-started").touch()
        with patch.object(release, "check_app", return_value={"CDHash": "different"}), \
                patch.object(release.subprocess, "run") as run, self.assertRaisesRegex(SystemExit, "Archive changed"):
            release.finish(self.work, self.manifest)
        run.assert_not_called()

    def test_pending_export_never_publishes_files(self):
        (self.work / "submission-started").touch()
        pending = subprocess.CompletedProcess([], 1, "Archive is processing")
        with patch.object(release, "check_app", return_value={"CDHash": "archive"}), \
                patch.object(release.subprocess, "run", return_value=pending) as run, \
                contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit) as stopped:
            release.finish(self.work, self.manifest)
        self.assertEqual(stopped.exception.code, 75)
        self.assertEqual(run.call_args.args[0][:2], ["xcodebuild", "-exportNotarizedApp"])
        self.assertFalse((self.work / "assets").exists())

    def test_packaging_checks_the_extracted_zip_under_private_umask(self):
        self.addCleanup(os.umask, os.umask(0o077))
        for path in [self.app, *self.app.rglob("*")]:
            if path.is_symlink():
                continue
            path.chmod(0o700 if path.is_dir() or path.name == "Skymra" else 0o600)
        (self.work / "submission-started").touch()
        real_run = subprocess.run

        def export_or_ditto(command, **kwargs):
            if command[:2] == ["xcodebuild", "-exportNotarizedApp"]:
                export = Path(command[-1])
                export.mkdir()
                self.app.rename(export / release.APP)
                return subprocess.CompletedProcess(command, 0, "Mock accepted")
            self.assertEqual(command[0], "ditto")
            return real_run(command, **kwargs)

        def inspect(app, team, build, **kwargs):
            if not kwargs["distribution"]:
                return {"CDHash": "archive"}
            for path in [app, *app.rglob("*")]:
                if path.is_symlink():
                    continue
                mode = 0o755 if path.is_dir() or path.name in ("Skymra", "Autoupdate", "Updater", "Sparkle") else 0o644
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), mode)
            self.assertEqual((team, build, kwargs["distribution"]), (self.team, 24, True))
            return {"CDHash": "accepted"}

        with patch.object(release.subprocess, "run", side_effect=export_or_ditto), \
                patch.object(release, "check_app", side_effect=inspect) as inspect_mock, \
                contextlib.redirect_stdout(io.StringIO()):
            release.finish(self.work, self.manifest)
            self.assertEqual(inspect_mock.call_count, 3)
        self.assertEqual({p.name for p in (self.work / "assets").iterdir()},
                         {self.path.name, self.path.name + ".sha256"})


if __name__ == "__main__":
    unittest.main()
