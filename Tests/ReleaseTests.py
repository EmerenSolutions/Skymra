"""Offline release checks. No signing identities, Apple requests or live app launches."""

import contextlib
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.team = "AB12345678"
        self.manifest = dict(build=24, team=self.team, cdhash="archive")
        self.path = self.work / f"Skymra-{release.version()}-arm64.zip"
        self.app = self.work / release.APP
        contents = self.app / "Contents"
        (contents / "Resources").mkdir(parents=True)
        (contents / "Resources/LICENSE").write_bytes((release.ROOT / "LICENSE").read_bytes())
        (contents / "MacOS").mkdir()
        binary = contents / "MacOS/Skymra"
        binary.touch(mode=0o755)
        info = plistlib.loads((release.ROOT / "Info.plist").read_bytes())
        info["CFBundleVersion"] = "24"
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))

    def test_prepare_seeds_counter_and_records_the_exact_build(self):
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
                patch.object(release, "clean_commit", return_value="reviewed"), \
                patch.object(release.subprocess, "check_output", side_effect=simulate_build), \
                patch.object(release.subprocess, "run") as run, \
                patch.object(release, "check_app", return_value=development), contextlib.redirect_stdout(io.StringIO()):
            release.prepare(self.team, 23)
            self.assertEqual([call.args[0][0] for call in run.call_args_list],
                             ["tar", "./Tools/quality.sh", "./test.sh", "ditto"])
        work = self.work / "Library/Developer/Skymra/Releases" / release.version()
        manifest = json.loads((work / "release.json").read_text())
        self.assertEqual(manifest, dict(self.manifest, commit="reviewed", version=release.version()))
        info = plistlib.loads((work / release.ARCHIVE / "Info.plist").read_bytes())["ApplicationProperties"]
        self.assertEqual(info["CFBundleVersion"], "24")
        self.assertEqual(info["SigningIdentity"], development["Authority"])
        self.assertEqual(info["Team"], self.team)

    def test_signature_contract(self):
        signature = "\n".join(["Identifier=io.emeren.skymra", "CodeDirectory flags=0x10000(runtime)",
                              "Authority=Developer ID Application: Example", "Authority=Root", "Timestamp=Today",
                              "TeamIdentifier=" + self.team, "CDHash=accepted"])
        with patch.object(release, "output") as output, patch.object(release.subprocess, "run") as run:
            output.side_effect = ["arm64", signature]
            signed = release.check_app(self.app, self.team, 24, distribution=True)
            self.assertEqual(signed["CDHash"], "accepted")
            self.assertEqual([call.args[0][0] for call in run.call_args_list],
                             ["codesign", "bash", "xcrun", "spctl", "syspolicy_check"])
            for fragment in ("runtime", "Developer ID Application", self.team, "Timestamp", "CDHash"):
                with self.subTest(fragment=fragment), self.assertRaises(SystemExit):
                    output.side_effect = ["arm64", signature.replace(fragment, "invalid")]
                    release.check_app(self.app, self.team, 24, distribution=True)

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

    def test_packaging_checks_the_extracted_zip(self):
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
            self.assertTrue(os.access(app / "Contents/MacOS/Skymra", os.X_OK))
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
