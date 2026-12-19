"""Test the CLI and the Cloud Coach 'next' contract without installed skills."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


class CloudLab(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.launcher = self.home / "bin/cloud-lab"
        self.launcher.parent.mkdir()
        self.launcher.symlink_to(
            Path(__file__).resolve().parents[1] / "bin/bin/cloud-lab"
        )
        self.review = self.home / ".codex/skills/cloud-coach/scripts/review.py"

    def lab(self, *args, fails=False):
        result = subprocess.run(
            [self.launcher, *args],
            cwd=self.home,
            env={"HOME": str(self.home), "PATH": "/usr/bin:/bin"},
            stdin=subprocess.DEVNULL,
            text=True,
            capture_output=True,
            timeout=10,
            check=False,
        )
        self.assertEqual(result.returncode == 0, not fails, result.stderr)
        if fails:
            self.assertEqual(result.stdout, "")
            self.assertNotIn("Traceback", result.stderr)
            return result.stderr
        return result.stdout

    def reply(self, data, include_gke=False):
        args = ["next", "--include-gke"] if include_gke else ["next"]
        self.review.parent.mkdir(parents=True, exist_ok=True)
        self.review.write_text(
            f"import sys\nassert sys.argv[1:] == {args!r}\nprint({json.dumps(data)!r})\n"
        )

    def test_preview_and_coach(self):
        topics = [line.split()[0] for line in self.lab("--list").splitlines()]
        self.assertEqual(
            topics,
            [
                "ports",
                "selectors",
                "readiness",
                "kube-pull",
                "helm",
                "eks",
                "eks-pull",
                "gke",
                "gke-pull",
            ],
        )
        for topic in topics:
            with self.subTest(topic=topic):
                self.assertIn("MCP: none", self.lab(topic, "--preview"))
                prompt = self.lab(topic, "--level", "3", "--coach")
                self.assertIn("unscored", prompt)
                self.assertIn("Level 3", prompt)
                self.assertNotIn(str(self.home), prompt)

    def test_pull_cases_are_unscored(self):
        self.review.parent.mkdir(parents=True)
        self.review.write_text("raise SystemExit('unexpected schedule read')")
        for topic, evidence in (
            ("kube-pull", "FailedToRetrieveImagePullSecret"),
            ("eks-pull", "ecr:GetDownloadUrlForLayer"),
            ("gke-pull", "New pool node service account"),
        ):
            with self.subTest(topic=topic):
                prompt = self.lab(topic, "--level", "3", "--coach")
                self.assertIn("ImagePullBackOff", prompt)
                self.assertIn(evidence, prompt)
                self.assertIn("unscored", prompt)
                self.assertNotIn("Solved.", prompt)

    def test_daily_variants(self):
        for topic, mapped in [
            ("ports", "helm"),
            ("eks", "eks-pull"),
            ("gke", "gke-pull"),
            ("selectors", "selectors"),
            ("readiness", "readiness"),
        ]:
            with self.subTest(topic=topic):
                self.reply(
                    {"topic": topic, "level": 2, "ready": True}, include_gke=True
                )
                self.assertIn(
                    f"cloud-lab {mapped} --level 2",
                    self.lab("daily", "--include-gke", "--preview"),
                )
        self.reply(
            {"topic": "ports", "level": 3, "ready": True, "question": "progress marker"}
        )
        prompt = self.lab("daily", "--coach")
        self.assertIn("Level 3", prompt)
        self.assertNotIn("progress marker", prompt)
        self.reply({"caught_up": True, "next_due": "2099-01-01"})
        self.assertIn("2099-01-01", self.lab("daily"))

    def test_schedule_failure_is_private(self):
        for data in [
            None,
            "private marker",
            {"topic": "gke", "level": 1, "ready": True},
            {"topic": "ports", "level": True, "ready": True},
            {"topic": "eks", "level": 1, "ready": False},
        ]:
            if data is not None:
                self.reply(data)
            message = self.lab("daily", "--preview", fails=True)
            self.assertIn("cloud-lab random", message)
            self.assertNotIn("private marker", message)
        self.review.write_text("from pathlib import Path\nPath('called').touch()")
        preview = self.lab("random", "--level", "3", "--preview")
        self.assertIn("--level 3", preview)
        self.assertNotIn("cloud-lab gke", preview)
        self.assertFalse((self.home / "called").exists())

    def test_unsupported_requests(self):
        for args in [
            (),
            ("unknown",),
            ("--import", "."),
            ("daily", "--level", "2"),
            ("ports", "--include-gke"),
            ("random", "--level", "0"),
        ]:
            self.assertIn("cloud-lab", self.lab(*args, fails=True))
        self.assertIn("Codex", self.lab("--verify", fails=True))

    def test_optional_helm(self):
        helm = self.home / ".cache/dotfiles/cloud-lab/helm"
        helm.parent.mkdir(parents=True)
        self.assertIn("Static check only", self.lab("helm", "--preview"))
        helm.symlink_to("/usr/bin/false")
        self.assertIn("Static check only", self.lab("helm", "--preview"))
        helm.unlink()
        helm.write_bytes(b"not helm")
        os.chmod(helm, 0o700)
        self.assertIn("Static check only", self.lab("helm", "--preview"))


if __name__ == "__main__":
    unittest.main()
