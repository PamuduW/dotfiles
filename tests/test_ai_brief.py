"""Test the installed command against disposable Git repositories."""

import subprocess
import tempfile
import unittest
from pathlib import Path

CLI = Path(__file__).resolve().parents[1] / "bin/bin/ai-brief"


class Brief(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.cwd = self.home
        self.env = {
            "PATH": "/usr/bin:/bin",
            "HOME": str(self.home),
            "GIT_CONFIG_NOSYSTEM": "1",
        }

    def run_cli(self, *args, code=0):
        p = subprocess.run(
            [CLI, *args],
            cwd=self.cwd,
            env=self.env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(code, p.returncode, p.stderr + p.stdout)
        return p.stdout if code != 2 else p.stderr

    def git(self, *args):
        subprocess.run(
            ["git", *args], cwd=self.cwd, env=self.env, capture_output=True, check=True
        )

    def checkout(self):
        self.git("init", "-q", "synthetic-private")
        self.cwd /= "synthetic-private"
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "user.name", "Test")
        self.git("commit", "--allow-empty", "-m", "initial")
        (self.cwd / "skills").mkdir()
        (self.cwd / "skills/example").write_text("example")
        self.git("add", "skills/example")
        self.git("commit", "-m", "add example")
        self.git("switch", "-c", "hidden-name")

    def stamp(self):
        text = self.run_cli("handoff", "--repo")
        self.assertNotIn("hidden-name", text)
        self.assertNotIn("synthetic-private", text)
        self.assertNotIn("private-file", text)
        return text.split("ai-brief resume ")[1].split()[0]

    def test_chat_only(self):
        text = self.run_cli("research", "Helm values")
        for phrase in (
            "Helm values",
            "primary sources",
            "version",
            "unverified",
            "read-only",
        ):
            self.assertIn(phrase, text)
        self.assertIn("same criteria", self.run_cli("compare", "A vs B"))
        self.assertIn("next action", self.run_cli("handoff"))
        self.assertEqual([], list(self.cwd.iterdir()))

    def test_invalid(self):
        self.run_cli("handoff", "--repo", code=2)
        self.run_cli("resume", "garbage", code=2)
        self.run_cli("research", "  ", code=2)
        self.run_cli("compare", "bad\x1b[0m", code=2)

    def test_note_uses_chat_only(self):
        text = self.run_cli("note")
        for phrase in (
            "Obsidian", "in chat", "Do not save", "primary source",
            "version", "verified_on", "open questions", "review trigger",
            "aliases", "tags", "unverified", "private",
        ):
            self.assertIn(phrase, text)
        self.assertNotIn("ai-brief resume", text)
        self.run_cli("note", "--repo", code=2)
        self.run_cli("note", "chat transcript", code=2)
        self.assertEqual([], list(self.cwd.iterdir()))

    def test_incident_is_a_chat_only_draft(self):
        text = self.run_cli("incident")
        for phrase in (
            "in chat",
            "confirmed impact",
            "hypotheses",
            "time zone",
            "recovery",
            "unknown",
            "Do not post",
            "secrets",
            "next check",
        ):
            self.assertIn(phrase, text)
        self.assertNotIn("ai-brief resume", text)
        for arg in ("--repo", "--task", "log excerpt"):
            self.run_cli("incident", arg, code=2)
        self.assertEqual([], list(self.cwd.iterdir()))

    def test_research_snapshot_and_two_handoffs(self):
        self.checkout()
        first = self.stamp()
        text = self.run_cli("research", "Verify this checkout", "--repo")
        self.assertIn("verify the checkout", text)
        self.assertIn("ai-brief resume " + first, text)
        self.git("switch", "-c", "second")
        second = self.stamp()
        self.assertNotEqual(first, second)
        self.assertIn("match", self.run_cli("resume", second))
        self.assertIn("branch", self.run_cli("resume", first, code=1))
        self.git("switch", "hidden-name")
        self.assertIn("match", self.run_cli("resume", first))
        self.assertFalse((self.cwd / "docs/handoffs/CURRENT.md").exists())

    def test_task_without_git(self):
        text = self.run_cli("handoff", "--task", "Demo_1-A")
        self.assertIn("Demo_1-A", text)
        self.assertNotIn("ai-brief resume", text)
        self.assertEqual([], list(self.cwd.iterdir()))
        self.run_cli("handoff", "--task", "a" * 64)
        for bad in ("", "_task", "a.b", "a b", "a\nb", "a" * 65, "a;id"):
            self.run_cli("handoff", "--task", bad, code=2)

    def test_two_tasks_one_checkout(self):
        self.checkout()

        def task_stamp(name):
            prompt = self.run_cli("handoff", "--repo", "--task", name)
            return prompt.split("ai-brief resume ")[1].split()[0]

        first = task_stamp("DEMO-1")
        second = task_stamp("DEMO-2")
        self.assertNotEqual(first, second)
        self.assertIn("match", self.run_cli("resume", first, "--task", "DEMO-1"))
        for other in ("DEMO-2", "demo-1"):
            self.assertIn(
                "mismatch", self.run_cli("resume", first, "--task", other, code=1)
            )
        self.assertIn("--task", self.run_cli("resume", first, code=2))
        self.run_cli("resume", self.stamp(), "--task", "DEMO-1", code=2)
        self.run_cli("resume", first.replace("DEMO-1", "bad!"), code=2)
        (self.cwd / "example").write_text("change")
        self.assertIn(
            "dirty", self.run_cli("resume", second, "--task", "DEMO-2", code=1)
        )

    def test_git_transitions(self):
        self.checkout()
        stamp = self.stamp()
        self.cwd /= "skills"
        self.assertIn("match", self.run_cli("resume", stamp))
        self.git("switch", "--detach")
        self.assertIn("branch", self.run_cli("resume", stamp, code=1))
        self.git("switch", "--detach", "HEAD~1")
        self.assertIn("commit", self.run_cli("resume", stamp, code=1))

    def test_dirty_is_never_verified(self):
        self.checkout()
        index = self.cwd / ".git/index"
        clean = self.stamp()
        private = self.cwd / "private-file\nname"
        private.write_text("one")
        before = index.stat().st_mtime_ns
        self.assertIn("changes", self.run_cli("resume", clean, code=1))
        dirty = self.stamp()
        private.write_text("two")
        self.assertIn("dirty", self.run_cli("resume", dirty, code=1))
        self.assertEqual(before, index.stat().st_mtime_ns)
        self.assertEqual("two", private.read_text())
        self.git("add", "--", private.name)
        self.assertNotEqual(dirty, self.stamp())

    def test_other_worktree_and_missing_repo(self):
        self.checkout()
        stamp = self.stamp()
        other = self.home / "other"
        self.git("worktree", "add", "--detach", str(other), "HEAD")
        self.cwd = other
        self.assertIn("worktree", self.run_cli("resume", stamp, code=1))
        self.cwd = self.home
        self.assertNotIn(str(self.home), self.run_cli("resume", stamp, code=2))

    def test_help_lists_prompt_modes(self):
        text = self.run_cli("--help")
        for phrase in ("research", "compare", "note", "incident", "handoff", "resume", "--repo"):
            self.assertIn(phrase, text)

    def test_unborn_branch_fails_without_a_partial_prompt(self):
        self.git("init", "-q")
        result = subprocess.run(
            [CLI, "research", "--repo", "question"],
            check=False,
            cwd=self.cwd,
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(2, result.returncode)
        self.assertEqual("", result.stdout)
        self.assertIn("HEAD", result.stderr)


if __name__ == "__main__":
    unittest.main()
